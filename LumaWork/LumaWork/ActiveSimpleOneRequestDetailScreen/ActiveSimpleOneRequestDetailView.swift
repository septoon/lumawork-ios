import Foundation
import SwiftUI
import UIKit

struct ActiveSimpleOneRequestDetailScreen: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme

    let record: SimpleOneRequestRecord
    var simpleOneAuthKey: String?
    var simpleOneStore: SimpleOneRequestsStore?
    var lumaWorkAuthToken: String?
    var personalComment: ClientPersonalComment?
    var onAddPersonalComment: (() -> Void)?
    var onEditPersonalComment: ((ClientPersonalComment) -> Void)?
    var onOpenWarehouseRequests: ((String) -> Void)?

    @State private var data: ActiveSimpleOneRequestData
    @State private var expandedSections: Set<ActiveSimpleOneSection> = [.task, .closureCode, .resolution]
    @State private var issueEquipmentError: String?
    @State private var chatQuestionsNotice: String?
    @State private var browserDestination: SimpleOneBrowserDestination?
    @State private var companyLookupSelection: CompanyLookupSelection?
    @State private var callSettings = CallService.cached
    @State private var isHistoryPresented = false

    init(
        record: SimpleOneRequestRecord,
        simpleOneAuthKey: String? = nil,
        simpleOneStore: SimpleOneRequestsStore? = nil,
        lumaWorkAuthToken: String? = nil,
        personalComment: ClientPersonalComment? = nil,
        onAddPersonalComment: (() -> Void)? = nil,
        onEditPersonalComment: ((ClientPersonalComment) -> Void)? = nil,
        onOpenWarehouseRequests: ((String) -> Void)? = nil
    ) {
        self.record = record
        self.simpleOneAuthKey = simpleOneAuthKey
        self.simpleOneStore = simpleOneStore
        self.lumaWorkAuthToken = lumaWorkAuthToken
        self.personalComment = personalComment
        self.onAddPersonalComment = onAddPersonalComment
        self.onEditPersonalComment = onEditPersonalComment
        self.onOpenWarehouseRequests = onOpenWarehouseRequests
        _data = State(initialValue: ActiveSimpleOneRequestData(record: record))
    }

    private var shouldShowIssueEquipmentAction: Bool {
        data.record.source == .active && simpleOneRecordURL != nil
    }

    private var simpleOneRecordURL: URL? {
        let sysID = data.record.sysID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sysID.isEmpty else { return nil }
        return AppConfig.configuredURL(AppConfig().simpleOneWebOrigin)
            .appendingPathComponent("record")
            .appendingPathComponent("itsm_request")
            .appendingPathComponent(sysID)
    }

    var body: some View {
        let terminal = warehouseTerminalID
        ZStack {
            ActiveRequestStyle.background
                .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    header(terminal: terminal)

                    if let issueEquipmentError {
                        AppNoticeBanner(text: issueEquipmentError, tint: AppTheme.dangerTint, isCritical: true)
                    }

                    RequestPersonalCommentSection(comment: personalComment, onAdd: onAddPersonalComment, onEdit: onEditPersonalComment)

                    ActiveRequestDisclosureCard(
                        title: ActiveSimpleOneSection.task.title,
                        isExpanded: binding(for: .task)
                    ) {
                        fieldStack(data.taskFields)
                    }

                    ForEach(data.visibleSections) { section in
                        ActiveRequestDisclosureCard(
                            title: section.title,
                            isExpanded: binding(for: section)
                        ) {
                            let fields = data.fields(for: section)
                            if fields.isEmpty {
                                ActiveRequestValueBlock(title: nil, value: "Нет данных")
                            } else {
                                fieldStack(fields)
                            }
                        }
                    }

                    if data.shouldShowEvotorDrivers {
                        EvotorDriversCard()
                    }

                    if let chatQuestionsNotice {
                        AppNoticeBanner(
                            text: chatQuestionsNotice,
                            tint: AppTheme.secondaryTint,
                            style: .information
                        )
                    }

                    if data.shouldShowChatQuestions {
                        ActiveRequestChatQuestionsBlock(
                            kaAndPinAction: {
                                copyKaAndPinQuestions()
                            },
                            ofdActivationAction: {
                                copyOFDAActivationQuestions()
                            },
                            autoregAction: {
                                openAutoregQuestions()
                            }
                        )
                    }

                    ActiveRequestManagerQuestionBlock {
                        copyManagerQuestion()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 14)
            }
            .modifier(IssueEquipmentBarModifier(isEnabled: shouldShowIssueEquipmentAction, issueEquipment: issueEquipment))
        }
        .sheet(item: $browserDestination) { destination in
            SimpleOneEmbeddedBrowser(destination: destination)
        }
        .sheet(item: $companyLookupSelection) { selection in
            CompanyLookupSheet(selection: selection, authToken: lumaWorkAuthToken)
        }
        .task(id: record.id) {
            if let token = lumaWorkAuthToken ?? LumaWorkSessionKeychain.readSession()?.token {
                await CallService.refresh(token)
                callSettings = CallService.cached
            }
        }
        .sheet(isPresented: $isHistoryPresented) {
            if let simpleOneStore {
                TerminalRequestHistorySheet(
                    terminalID: terminal,
                    simpleOneStore: simpleOneStore
                )
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let simpleOneStore {
                    HStack(spacing: 0) {
                        if let call = data.multicardCall(terminal: terminal, settings: callSettings) {
                            Menu {
                                if let number = call.number(.merchant) {
                                    Button("Звонок в ТСП") { dial(number) }
                                }
                                if let number = call.number(.coordinator) {
                                    Button("Звонок координатору") { dial(number) }
                                }
                            } label: {
                                Image(systemName: "phone.fill").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Позвонить")
                            Divider().frame(height: 18)
                        }
                        Button {
                            AppHaptics.trigger()
                            isHistoryPresented = true
                        } label: {
                            Image(systemName: "clock.arrow.circlepath").frame(width: 44, height: 44)
                        }
                        .disabled(!simpleOneStore.isAuthorized || SimpleOneTerminalHistory.normalizedTerminalID(terminal).isEmpty)
                        .accessibilityLabel("История выездов")
                    }
                    .font(.system(size: 18, weight: .medium))
                    .tint(colorScheme == .dark ? .mint : AppTheme.primaryTint)
                }
            }
        }
        .alert("Номер скопирован", isPresented: $copiedCall) {
            Button("ОК", role: .cancel) {}
        } message: {
            Text("Вставьте номер в приложение «Телефон» и проверьте паузы перед звонком.")
        }
        .navigationTitle("Детали")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .appSidebarBackButton()
        .onChange(of: record) { _, newRecord in
            data = ActiveSimpleOneRequestData(record: newRecord)
        }
    }

    private func header(terminal: String) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 8) {
                AppSelectableText(
                    text: data.requestNumber,
                    textStyle: .title3,
                    weight: .bold,
                    pointSize: 20,
                    design: .rounded,
                    color: ActiveRequestStyle.primaryText
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    AppHaptics.trigger()
                    UIPasteboard.general.string = data.requestNumber
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(ActiveRequestStyle.mutedText)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Скопировать номер заявки")
            }

            if let sla = data.sla {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        AppSelectableText(
                            text: sla.remainingText,
                            textStyle: .caption1,
                            weight: .bold,
                            color: sla.isOverdue ? AppTheme.dangerTint : ActiveRequestStyle.primaryText
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)

                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(ActiveRequestStyle.mutedText.opacity(0.18))
                                Capsule()
                                    .fill(sla.isOverdue ? AppTheme.dangerTint : ActiveRequestStyle.mutedText.opacity(0.95))
                                    .frame(width: max(8, proxy.size.width * CGFloat(sla.progress)))
                            }
                        }
                        .frame(height: 4)

                        Text("SLA")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ActiveRequestStyle.mutedText)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                let requestType = data.requestTypeText
                ActiveRequestHeaderMetric(icon: "alarm", title: data.deadlineText)
                ActiveRequestHeaderMetric(requestType: requestType, title: requestType)
                ActiveRequestHeaderMetric(
                    prefix: "TID",
                    title: data.terminalID,
                    isLinkLike: !terminal.isEmpty,
                    action: terminal.isEmpty ? nil : {
                        AppClipboard.copyTerminalID(terminal)
                    },
                    longPressAction: onOpenWarehouseRequests == nil || terminal.isEmpty ? nil : {
                        onOpenWarehouseRequests?(terminal)
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @State private var copiedCall = false

    private func dial(_ number: String) {
        if let url = URL(string: "tel:" + number), url.absoluteString == "tel:" + number {
            openURL(url) { accepted in
                if !accepted { copyCall(number) }
            }
        } else {
            copyCall(number)
        }
    }

    private func copyCall(_ number: String) {
        UIPasteboard.general.string = number
        copiedCall = true
    }

    private var warehouseTerminalID: String {
        let direct = data.record.terminalID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard direct.isEmpty else { return direct }
        return value(for: ["ID терминал", "ID терминала"], in: warehouseInformationFields(data.record))
    }

    private func fieldStack(_ fields: [ActiveSimpleOneField]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(fields) { field in
                let opensYandexMaps = isAddressField(field)
                let opensCompanyLookup = isMerchantTINField(field)
                ActiveRequestValueBlock(
                    title: field.title,
                    value: field.value,
                    isLinkLike: field.isLinkLike || opensYandexMaps,
                    action: opensYandexMaps
                        ? { AppClipboard.copy(field.value, message: "Адрес скопирован") }
                        : opensCompanyLookup ? { openCompanyLookup(for: field.value) } : nil,
                    longPressAction: opensYandexMaps ? { openYandexMaps(for: field.value) } : opensCompanyLookup ? {
                        AppClipboard.copy(field.value, message: "ИНН скопирован")
                    } : nil,
                    accessibilityHint: opensYandexMaps ? "Коснитесь, чтобы скопировать адрес. Удерживайте, чтобы открыть Яндекс Карты." : opensCompanyLookup
                        ? "Коснитесь, чтобы открыть данные организации. Удерживайте, чтобы скопировать ИНН."
                        : ""
                )
            }
        }
    }

    private func isAddressField(_ field: ActiveSimpleOneField) -> Bool {
        field.title?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "ru_RU")) == "адрес:"
    }

    private func isMerchantTINField(_ field: ActiveSimpleOneField) -> Bool {
        field.title?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "ru_RU")) == "инн тсп:"
    }

    private func openCompanyLookup(for inn: String) {
        guard let selection = CompanyLookupSelection(inn: inn) else {
            AppBannerCenter.shared.show("Некорректный ИНН", style: .error)
            return
        }
        AppHaptics.trigger()
        companyLookupSelection = selection
    }

    private func binding(for section: ActiveSimpleOneSection) -> Binding<Bool> {
        Binding(
            get: { expandedSections.contains(section) },
            set: { isExpanded in
                withAnimation(.easeInOut(duration: 0.18)) {
                    if isExpanded {
                        expandedSections.insert(section)
                    } else {
                        expandedSections.remove(section)
                    }
                }
            }
        )
    }

    private func issueEquipment() {
        AppHaptics.trigger()
        issueEquipmentError = nil
        guard let url = simpleOneRecordURL else {
            issueEquipmentError = "Не удалось открыть заявку SimpleOne: нет sys_id."
            return
        }
        browserDestination = SimpleOneBrowserDestination(url: url, authKey: simpleOneAuthKey)
    }

    private func copyKaAndPinQuestions() {
        copyChatQuestion(message: data.kaAndPinMessage)
    }

    private func copyOFDAActivationQuestions() {
        copyChatQuestion(message: data.ofdActivationMessage)
    }

    private func openAutoregQuestions() {
        copyChatQuestion(message: data.autoregMessage)

        if let appURL = ActiveRequestChatQuestions.telegramAppURL,
           UIApplication.shared.canOpenURL(appURL) {
            UIApplication.shared.open(appURL)
        } else if let webURL = ActiveRequestChatQuestions.telegramWebURL {
            openURL(webURL)
        } else {
            chatQuestionsNotice = "Ссылка на чат не настроена."
        }
    }

    private func copyManagerQuestion() {
        copyChatQuestion(message: data.managerQuestionMessage)
    }

    private func copyChatQuestion(message: String) {
        chatQuestionsNotice = nil
        AppHaptics.trigger()
        AppClipboard.copy(message, message: "Ткст скопирован", deduplicateFeedback: false)
    }

    private func openYandexMaps(for address: String) {
        guard let url = address.yandexMapsURL else { return }
        AppHaptics.trigger()
        browserDestination = SimpleOneBrowserDestination(url: url, authKey: nil, title: "Яндекс Карты")
    }
}

// Scrolling changes only the overlay, leaving the request fields and toolbar intact.
private struct IssueEquipmentBarModifier: ViewModifier {
    let isEnabled: Bool
    let issueEquipment: () -> Void
    @State private var isHidden = false

    func body(content: Content) -> some View {
        content
            .appObserveVerticalScroll(isEnabled: isEnabled) { direction in
                let shouldHide = direction == .down
                if isHidden != shouldHide { isHidden = shouldHide }
            }
            .overlay(alignment: .bottom) {
                if isEnabled {
                    issueEquipmentActionBar
                        .appBottomFloatingVisibility(isHidden: isHidden)
                }
            }
    }

    private var issueEquipmentActionBar: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(ActiveRequestStyle.cardStroke)
                .frame(height: 1)

            Button {
                issueEquipment()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "safari.fill")
                        .font(.body.weight(.semibold))

                    Text("Выдача оборудования")
                        .font(.headline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AppTheme.primaryTint)
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.top, 0)
            .padding(.bottom, 8)
            .offset(y: 14)
            .background(.ultraThinMaterial)
        }
    }
}
