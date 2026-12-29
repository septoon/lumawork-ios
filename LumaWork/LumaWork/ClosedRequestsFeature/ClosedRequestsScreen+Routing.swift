import Foundation
import SwiftUI

extension ClosedRequestsScreen {
    @ViewBuilder
    func requestDetailDestination(for route: RequestDetailRoute) -> some View {
        switch route {
        case .closed(let record):
            let detailRecord = simpleOneDetailRecord(from: record)
            ActiveSimpleOneRequestDetailScreen(
                record: detailRecord,
                simpleOneStore: simpleOneStore,
                lumaWorkAuthToken: sessionStore.authToken,
                personalComment: personalComment(for: detailRecord),
                onAddPersonalComment: addCommentAction(for: detailRecord),
                onEditPersonalComment: { comment in
                    openClientCommentEditor(record: detailRecord, existingComment: comment)
                },
                onOpenWarehouseRequests: openWarehouseRequests(for:)
            )
        case .simpleOne(let record):
            if record.source == .active {
                ActiveSimpleOneRequestDetailScreen(
                    record: record,
                    simpleOneAuthKey: simpleOneStore.browserAuthKey,
                    simpleOneStore: simpleOneStore,
                    lumaWorkAuthToken: sessionStore.authToken,
                    personalComment: personalComment(for: record),
                    onAddPersonalComment: addCommentAction(for: record),
                    onEditPersonalComment: { comment in
                        openClientCommentEditor(record: record, existingComment: comment)
                    },
                    onOpenWarehouseRequests: openWarehouseRequests(for:)
                )
            } else {
                SimpleOneRequestDetailScreen(
                    record: record,
                    lumaWorkAuthToken: sessionStore.authToken,
                    personalComment: personalComment(for: record),
                    onAddPersonalComment: addCommentAction(for: record),
                    onEditPersonalComment: { openClientCommentEditor(record: record, existingComment: $0) },
                    onOpenWarehouseRequests: openWarehouseRequests(for:)
                )
            }
        case .closedSimpleOne(let record):
            ActiveSimpleOneRequestDetailScreen(
                record: record,
                simpleOneStore: simpleOneStore,
                lumaWorkAuthToken: sessionStore.authToken,
                personalComment: personalComment(for: record),
                onAddPersonalComment: addCommentAction(for: record),
                onEditPersonalComment: { comment in
                    openClientCommentEditor(record: record, existingComment: comment)
                },
                onOpenWarehouseRequests: openWarehouseRequests(for:)
            )
        }
    }

    private func addCommentAction(for record: SimpleOneRequestRecord) -> (() -> Void)? {
        guard shouldShowClientComment(for: record) else { return nil }
        return { openClientCommentEditor(record: record) }
    }

    func personalComment(for record: SimpleOneRequestRecord) -> ClientPersonalComment? {
        guard shouldShowClientComment(for: record) else { return nil }
        return clientCommentsStore.comment(
            forTIN: clientCommentTIN(for: record),
            address: simpleOneAddressText(record),
            terminalID: simpleOneTerminalIDText(record)
        )
    }

    func openClientCommentEditor(record: SimpleOneRequestRecord, existingComment: ClientPersonalComment? = nil) {
        guard shouldShowClientComment(for: record) else { return }
        openClientCommentEditor(
            tin: existingComment?.displayTIN ?? clientCommentTIN(for: record),
            existingComment: existingComment,
            currentTarget: clientCommentTarget(for: record),
            currentTerminalID: simpleOneTerminalIDText(record)
        )
    }

    func openClientCommentEditor(
        tin rawTIN: String,
        existingComment: ClientPersonalComment? = nil,
        currentTarget: ClientPersonalCommentTarget? = nil,
        currentTerminalID: String = ""
    ) {
        let normalizedTIN = ClientPersonalCommentsStore.normalizedTIN(rawTIN)
        clientCommentTargetOptions = clientCommentTargets(forTIN: rawTIN, including: currentTarget)
        clientCommentCurrentTarget = currentTarget
        clientCommentCurrentTerminalID = currentTerminalID
        clientCommentTerminalOptions = clientCommentTerminals(
            forTIN: rawTIN,
            including: currentTerminalID,
            at: currentTarget
        )
        if let cachedDraft = ClientPersonalCommentDraftStore.load(),
           !normalizedTIN.isEmpty,
           cachedDraft.normalizedTIN == normalizedTIN,
           cachedDraft.serverID == existingComment?.id,
           (existingComment != nil
                || cachedDraft.selectedTargetKeys == (currentTarget.map { Set([$0.normalizedKey]) } ?? [])) {
            clientCommentDraft = cachedDraft
            return
        }

        if let existingComment {
            var draft = ClientPersonalCommentDraft(comment: existingComment, fallbackTIN: rawTIN)
            if !existingComment.targets.isEmpty,
               let currentTarget,
               existingComment.targets.contains(where: { $0.normalizedKey == currentTarget.normalizedKey }) {
                let normalizedID = normalizedClientCommentTerminalID(currentTerminalID)
                if !normalizedID.isEmpty,
                   !draft.terminalIDs.contains(where: { normalizedClientCommentTerminalID($0) == normalizedID }) {
                    draft.terminalIDs.append(currentTerminalID)
                }
            }
            clientCommentDraft = draft
            return
        }

        var draft = ClientPersonalCommentDraft()
        draft.tin = rawTIN.filter(\.isNumber)
        if let currentTarget {
            draft.targets = [currentTarget]
            draft.terminalIDs = clientCommentTerminalOptions
                .filter {
                    ClientPersonalCommentMatchingIndex.normalizedAddress($0.address) == currentTarget.normalizedKey
                }
                .map(\.terminalID)
        }
        if draft.terminalIDs.isEmpty,
           !currentTerminalID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft.terminalIDs = [currentTerminalID]
        }
        clientCommentDraft = draft
    }

    func clientCommentActionButton(
        tin rawTIN: String,
        existingComment: ClientPersonalComment?,
        currentTarget: ClientPersonalCommentTarget? = nil,
        currentTerminalID: String = ""
    ) -> some View {
        Button {
            AppHaptics.trigger()
            openClientCommentEditor(
                tin: rawTIN,
                existingComment: existingComment,
                currentTarget: currentTarget,
                currentTerminalID: currentTerminalID
            )
        } label: {
            HStack(spacing: 8) {
                Image(systemName: existingComment == nil ? "text.bubble" : "pencil")
                    .font(.caption.weight(.semibold))
                Text(existingComment == nil ? "Добавить личный комментарий" : "Редактировать комментарий")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(AppTheme.primaryTint)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.primaryTint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(AppTheme.primaryTint.opacity(0.18), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    func shouldShowClientComment(for record: SimpleOneRequestRecord) -> Bool {
        shouldShowClientComment(forRequestType: simpleOneRequestTypeText(record))
    }

    func shouldShowClientComment(forRequestType requestType: String) -> Bool {
        !isReturnEquipment(requestType)
    }

    func clientCommentTargets(
        forTIN rawTIN: String,
        including currentTarget: ClientPersonalCommentTarget?
    ) -> [ClientPersonalCommentTarget] {
        let normalizedTIN = ClientPersonalCommentsStore.normalizedTIN(rawTIN)
        guard !normalizedTIN.isEmpty else {
            return currentTarget.map { [$0] } ?? []
        }

        var targetsByKey: [String: ClientPersonalCommentTarget] = [:]
        func append(_ target: ClientPersonalCommentTarget?) {
            guard let target else { return }
            targetsByKey[target.normalizedKey] = target
        }

        append(currentTarget)

        for record in simpleOneStore.activeRequests + simpleOneStore.closedRequests + closedSimpleOneStore.records + warehouseSearchRecords {
            guard shouldShowClientComment(for: record) else { continue }
            guard ClientPersonalCommentsStore.normalizedTIN(simpleOneMerchantTINText(record)) == normalizedTIN else { continue }
            append(clientCommentTarget(for: record))
        }

        for record in closedRequests {
            guard shouldShowClientComment(forRequestType: record.requestType) else { continue }
            guard clientCommentTIN(for: record) == normalizedTIN else { continue }
            append(clientCommentTarget(address: record.address))
        }

        return targetsByKey.values.sorted { lhs, rhs in
            lhs.displayText.localizedCaseInsensitiveCompare(rhs.displayText) == .orderedAscending
        }
    }

    func clientCommentTerminals(
        forTIN rawTIN: String,
        including currentTerminalID: String,
        at currentTarget: ClientPersonalCommentTarget?
    ) -> [ClientPersonalCommentTerminalOption] {
        let normalizedTIN = ClientPersonalCommentsStore.normalizedTIN(rawTIN)
        var optionsByID: [String: ClientPersonalCommentTerminalOption] = [:]

        func append(terminalID: String, address: String) {
            let key = normalizedClientCommentTerminalID(terminalID)
            guard !key.isEmpty else { return }
            if optionsByID[key] == nil || optionsByID[key]?.address.isEmpty == true {
                optionsByID[key] = ClientPersonalCommentTerminalOption(
                    terminalID: terminalID.trimmingCharacters(in: .whitespacesAndNewlines),
                    address: address
                )
            }
        }

        append(terminalID: currentTerminalID, address: currentTarget?.address ?? "")
        guard !normalizedTIN.isEmpty else { return Array(optionsByID.values) }

        for record in simpleOneStore.activeRequests + simpleOneStore.closedRequests
            + closedSimpleOneStore.records + warehouseSearchRecords {
            guard clientCommentTIN(for: record) == normalizedTIN else { continue }
            append(terminalID: simpleOneTerminalIDText(record), address: simpleOneAddressText(record))
        }
        for record in closedRequests {
            guard clientCommentTIN(for: record) == normalizedTIN else { continue }
            append(terminalID: record.terminalID, address: record.address)
        }
        return optionsByID.values.sorted {
            $0.terminalID.localizedStandardCompare($1.terminalID) == .orderedAscending
        }
    }

    func clientCommentTIN(for record: SimpleOneRequestRecord) -> String {
        ClosedRequestsMerchantTINSupport.normalizedValidTIN(simpleOneMerchantTINText(record))
    }

    func clientCommentTIN(for record: ClosedRequestRecord) -> String {
        [record.merchantTIN, searchInfoValue(for: "ИНН ТСП", in: record)]
            .map { ClosedRequestsMerchantTINSupport.normalizedValidTIN($0 ?? "") }
            .first(where: { !$0.isEmpty }) ?? ""
    }

    func isDismountingRequest(_ rawType: String) -> Bool {
        let type = rawType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return type == "dismounting"
            || type.contains("демонтаж")
    }

    func normalizedClientCommentTerminalID(_ raw: String) -> String {
        ClientPersonalCommentsStore.normalizedScopeText(raw)
    }

    func clientCommentTarget(for record: SimpleOneRequestRecord) -> ClientPersonalCommentTarget? {
        clientCommentTarget(
            address: simpleOneAddressText(record)
        )
    }

    func clientCommentTarget(address: String) -> ClientPersonalCommentTarget? {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddress.isEmpty else { return nil }
        return ClientPersonalCommentTarget(address: trimmedAddress)
    }

    func simpleOneDetailRecord(from record: ClosedRequestRecord) -> SimpleOneRequestRecord {
        let statusText = closedRequestStatusText(for: record)
        let tableFields = closedRequestDetailFields(from: record, statusText: statusText)
        return SimpleOneRequestRecord(
            source: .closed,
            sysID: record.requestNumber,
            number: record.requestNumber,
            incomingNumber: firstNonEmpty([record.incomingNumber, record.requestNumber]),
            registeredAt: record.registeredAt,
            state: statusText,
            stateRaw: record.rawStatus,
            shortDescription: record.shortDescription,
            assignmentGroup: record.workgroup,
            requestType: record.requestType,
            address: record.address,
            customer: record.customer,
            deadline: firstNonEmpty([record.registeredAt, record.closedAt]),
            resolvedAt: record.closedAt,
            completedAt: record.completedAt,
            closedAt: record.closedInMulticardAt,
            assignedUser: record.engineerName,
            terminalModel: record.terminalModel,
            terminalID: record.terminalID,
            contactPerson: record.contactPerson ?? "",
            contactPhone: record.contactPhone,
            engineerComment: record.engineerComment,
            closureCode: record.closureCode,
            resolution: record.resolution,
            additionalInformation: firstNonEmpty([record.additionalInformation, record.engineerComment]).isEmpty
                ? nil
                : firstNonEmpty([record.additionalInformation, record.engineerComment]),
            description: record.rawInfo,
            installedFiscalStorageSerialNumber: record.installedFiscalStorageSerialNumber,
            ofdTariffActivationCode: record.ofdTariffActivationCode,
            usedSIMCard: record.usedSIMCard,
            tableFields: tableFields
        )
    }

    func closedRequestDetailFields(from record: ClosedRequestRecord, statusText: String) -> [ClosedRequestInfoField] {
        var fields = record.infoFields
        func normalizedKey(_ key: String) -> String {
            key.components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "ru_RU"))
        }
        var keys = Set(fields.map { normalizedKey($0.key) })
        func appendDetailField(_ key: String, _ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, keys.insert(normalizedKey(key)).inserted else { return }
            fields.append(ClosedRequestInfoField(key: key, value: trimmed))
        }

        appendDetailField("МК Статус", statusText)
        appendDetailField("Код статуса", record.rawStatus ?? "")
        appendDetailField("Время создания в МК", firstNonEmpty([record.registeredAt, record.closedAt]))
        appendDetailField("Тип заявки", record.requestType)
        appendDetailField("Заказчик", record.customer)
        appendDetailField("Kонтактное лицо", record.contactPerson ?? "")
        appendDetailField("Номер телефона ТСП", record.contactPhone ?? "")
        appendDetailField("Адрес установки терминала", record.address)
        appendDetailField("ИНН ТСП", record.merchantTIN ?? "")
        appendDetailField("ID терминал", record.terminalID)
        appendDetailField("Код закрытия", record.closureCode ?? "")
        appendDetailField("Решение", record.resolution ?? "")
        appendDetailField("Оборудование POS", record.posEquipment ?? "")
        appendDetailField("Серийный номер демонтируемого ТО", record.dismantledEquipmentSerialNumber ?? "")
        appendDetailField("Серийный номер установленного ФН", record.installedFiscalStorageSerialNumber ?? "")
        appendDetailField("Использованный код активации тарифа ОФД", record.ofdTariffActivationCode ?? "")
        appendDetailField("Использованная SIM карта", record.usedSIMCard ?? "")
        appendDetailField("Доп. информация", record.engineerComment)
        appendDetailField("Предельный срок СУТС", record.deadline ?? "")
        appendDetailField("Время выполнения", record.completedAt ?? "")
        appendDetailField("Дата закрытия в МК", record.closedInMulticardAt ?? "")
        appendDetailField("Доп. информация", record.additionalInformation ?? "")
        return fields
    }
}
