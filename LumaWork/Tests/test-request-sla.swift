import Foundation

@main struct RequestSLATests {
    static func main() throws {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let now = Date()
        var record = SimpleOneRequestRecord(
            source: .active, sysID: "sla-test", number: "REQ1", incomingNumber: "SUTS1",
            registeredAt: formatter.string(from: now.addingTimeInterval(-10 * 24 * 3_600)),
            state: "В работе", shortDescription: "", assignmentGroup: "", requestType: "install",
            address: "", customer: "", deadline: "", resolvedAt: "", assignedUser: "",
            terminalModel: "", terminalID: "", contactPerson: "", engineerComment: "", description: ""
        )
        let cases: [(TimeInterval, String, Bool)] = [
            (116.5 * 3_600, "Осталось 4 дн. 20 ч.", false),
            (25.5 * 3_600, "Осталось 1 дн. 1 ч.", false),
            (23.5 * 3_600, "Осталось 23 ч.", false),
            (30.5 * 60, "Осталось 30 мин.", false),
            (-49.5 * 3_600, "Просрочено на 2 дн. 1 ч.", true)
        ]
        for (interval, expected, overdue) in cases {
            record.deadline = formatter.string(from: now.addingTimeInterval(interval))
            let detail = ActiveSimpleOneRequestData(record: record).sla!
            guard detail.remainingText.contains(expected) else {
                throw NSError(domain: "SLA", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Expected \(expected), got \(detail.remainingText)"
                ])
            }
            precondition(detail.remainingText == record.slaStatusText)
            precondition(detail.isOverdue == overdue)
        }
        record.deadline = ""
        precondition(record.slaStatusText == nil)
        precondition(ActiveSimpleOneRequestData(record: record).sla == nil)
        let boundaries: [(TimeInterval, String)] = [
            (0, "Осталось 1 мин."),
            (59, "Осталось 1 мин."),
            (24 * 3_600, "Осталось 24 ч. 0 мин."),
            (24 * 3_600 + 60, "Осталось 1 дн. 0 ч.")
        ]
        for (interval, expected) in boundaries {
            precondition(SimpleOneRequestRecord.slaStatusText(for: interval) == expected)
        }
        print("Request SLA: 5 duration cases, 4 boundaries and missing deadline passed")

        record.tableFields = [
            .init(key: "  МК   статус ", value: " Ожидание "),
            .init(key: "МК Статус", value: "Другой статус"),
            .init(key: "ID терминал", value: "null"),
            .init(key: "Оборудование POS", value: "Информация отсутствует")
        ]
        record.description = "ID терминал: T1<br>Оборудование POS: 1234<br>Тип устанавливаемого ТО: universal_pos"
        record.additionalInformation = "Тип устанавливаемого ТО: intel_pin\nИНН ТСП: 0011223344"
        let detail = ActiveSimpleOneRequestData(record: record)
        precondition(detail.multicardStatusText == "Ожидание")
        precondition(detail.terminalID.isEmpty)
        precondition(!detail.fields(for: .install).contains { $0.title == "S/N терминала:" })
        precondition(detail.installType == "universal_pos")
        precondition(detail.fields(for: .client).contains { $0.value == "0011223344" })
        record.description = ""
        precondition(ActiveSimpleOneRequestData(record: record).shouldShowEvotorDrivers)
        print("Request details: duplicate labels, placeholders, source priority and record refresh passed")
    }
}
