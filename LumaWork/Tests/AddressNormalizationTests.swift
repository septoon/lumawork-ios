import Foundation

@main
struct AddressNormalizationTests {
    static func main() throws {
        let url = Bundle.main.url(forResource: "crimea-localities", withExtension: "json")!
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let rows = json["localities"] as! [[String: Any]]
        precondition(rows.count == 1061)
        for row in rows {
            let name = row["name"] as! String
            let center = row["adminCenter"] as! String
            let region = row["region"] as! String
            let raw = [region, row["municipality"] as! String, name, "ул. Ялта", "17/2А"].joined(separator: ", ")
            let expected = (center == name ? "" : center + ", ") + name + ", ул. Ялта, 17/2А"
            precondition(raw.normalizedAddressStartingFromAlushta() == expected, raw)
            precondition(expected.normalizedAddressStartingFromAlushta() == expected, raw)
            if center != name {
                precondition(expected.normalizedAddressStartingFromAlushta(forMap: true) == region + ", " + expected, raw)
            }
        }

        var cases = [
            ("298520,Республика Крым,Малореченское,ул. Садовая, 17", "Алушта, Малореченское, ул. Садовая, 17"),
            ("г.Алушта, с. МАЛОРЕЧЕНСКОЕ ,ул. Садовая,17/2А, корп. 3,стр. 4", "Алушта, Малореченское, ул. Садовая, 17/2А, корп. 3, стр. 4"),
            ("Кировский р-н,с. Садовое,ул. Мира,1", "Кировское, Садовое, ул. Мира, 1"),
            ("Нижнегорский район,Садовое, ул. Мира,1", "Нижнегорский, Садовое, ул. Мира, 1"),
            ("с. Приветное, муниципальный округ Алушта, ул. Мира,1", "Алушта, Приветное, ул. Мира, 1"),
            ("298520,Республика Крым,Садовое,ул. Мира,1", "298520, Республика Крым, Садовое, ул. Мира, 1"),
            ("298520,Неизвестное,, ул. Ялта,1", "298520, Неизвестное, ул. Ялта, 1"),
            ("ул. Алушта,Малореченское,1", "ул. Алушта, Малореченское, 1"),
            ("Бахчисарайский район, с. Зелёное,ул. Мира,2", "Бахчисарай, Зеленое, ул. Мира, 2"),
            ("г. Севастополь, п. Солнечное,ул. Мира,1", "Андреевка, Солнечное, ул. Мира, 1"),
            ("пгт.   Гурзуф, ул. Мира,1", "Ялта, Гурзуф, ул. Мира, 1"),
            ("299000,г. Ялта,ул. Мира,1", "Ялта, ул. Мира, 1"),
            ("299000,г. Севастополь,ул. Мира,1", "Севастополь, ул. Мира, 1"),
            ("299000,г. Алушта,ул. Мира,1", "Алушта, ул. Мира, 1"),
            ("299000,г. Джанкой,ул. Мира,1", "Джанкой, ул. Мира, 1"),
            ("299000,г. Симферополь,ул. Мира,1", "Симферополь, ул. Мира, 1"),
        ]
        for region in ["КРЫМ РЕСП.", "Крым респ", "Крым респ..", "Респ Крым", "Респ. Крым", "  рЕсП.   КРЫМ "] {
            cases.append(("\(region), ДЖАНКОЙСКИЙ Р-Н, С. МАСЛОВО, ул. Мира, д. 17/2А",
                          "Джанкой, Маслово, ул. Мира, д. 17/2А"))
            cases.append(("\(region), ДЖАНКОЙСКИЙ Р-Н, С. КРАСНОДОЛЬНОЕ, УЛ. САДОВАЯ, 9Б",
                          "Джанкой, Краснодольное, УЛ. САДОВАЯ, 9Б"))
        }
        for (raw, expected) in cases {
            let display = raw.normalizedAddressStartingFromAlushta()
            precondition(display == expected, "Unexpected address: \(display)")
            precondition(display.normalizedAddressStartingFromAlushta() == display)
        }

        let (raw, expected) = cases[0]
        let active = SimpleOneRequestRecord(source: .active, sysID: "1", number: "1", incomingNumber: "",
            state: "", shortDescription: "", assignmentGroup: "", requestType: "install", address: raw,
            customer: "", deadline: "", resolvedAt: "", assignedUser: "", terminalModel: "", terminalID: "",
            contactPerson: "", engineerComment: "", description: "")
        precondition(active.searchText.contains("алушта"))
        let client = ActiveSimpleOneRequestData(record: active).fields(for: .client)
        precondition(client.filter { $0.title == "Адрес:" }.map(\.value) == [expected])
        let closed = ClosedRequestRecord(requestNumber: "1", shortDescription: "", status: "", engineerShift: "",
            workgroup: "", requestType: "install", address: raw, customer: "", engineerName: "", terminalModel: "",
            engineerComment: "", closedAt: "", terminalID: "", incomingNumber: "", infoFields: [], rawInfo: "")
        let entry = ClosedRequestsIndexBuilder.build(records: [closed])[0]
        precondition(entry.item.normalizedAddress == expected && entry.searchText.contains("алушта"))
        let link = URLComponents(url: expected.yandexMapsURL!, resolvingAgainstBaseURL: false)!
        precondition(link.queryItems?.first { $0.name == "text" }?.value == "Крым, " + expected)
        let route = YandexRouteLinks.webURL(baseURL: "https://yandex.ru/maps/", addresses: [raw, "Ялта, Мира, 2"])!
        precondition(route.absoluteString.removingPercentEncoding!.contains("Крым, " + expected))
        print("Passed \(cases.count) addresses, search, card and Yandex links")
    }
}
