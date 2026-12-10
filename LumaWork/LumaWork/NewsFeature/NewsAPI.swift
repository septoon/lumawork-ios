import Foundation

struct NewsCover: Codable, Hashable {
    let id: String
    let url: String
    let width: Int
    let height: Int
    let mimeType: String
}

struct NewsSummary: Codable, Identifiable, Hashable {
    let id: String
    let title: String?
    let cover: NewsCover?
    let textPreview: String?
    let publishedAt: Date
}

struct NewsArticle: Codable, Equatable {
    let id: String
    let title: String?
    let cover: NewsCover?
    let text: String
    let publishedAt: Date
}

enum NewsStatus: String, Decodable {
    case draft, published

    var title: String {
        switch self {
        case .draft: "Черновик"
        case .published: "Опубликовано"
        }
    }
}

struct AdminNewsSummary: Decodable, Identifiable {
    let id: String
    let title: String?
    let textPreview: String
    let status: NewsStatus
    let revision: Int
    let createdAt: Date
    let publishedAt: Date?
}

struct AdminNewsArticle: Decodable {
    let id: String
    let title: String?
    let text: String
    let cover: NewsCover?
    let status: NewsStatus
    let revision: Int
    let createdAt: Date
    let updatedAt: Date
    let publishedAt: Date?
    let publicationRecordedAt: Date?
}

struct NewsPage<Item: Decodable & Identifiable>: Decodable {
    let items: [Item]
    let nextCursor: String?
    var searchQuery: String? = nil
}

private struct NewsDetail<Item: Decodable>: Decodable {
    let item: Item
}

struct NewsAPIError: LocalizedError {
    let status: Int
    let code: String?
    let message: String?
    let requiredPermission: String?
    var isConflict: Bool { status == 409 }
    var isMissing: Bool { status == 404 }
    var isInvalidCursor: Bool { status == 400 && code == "NEWS_INVALID_CURSOR" }
    var mayHaveCommitted: Bool { status >= 500 }

    var errorDescription: String? {
        if status == 401 { return "Сессия истекла. Войдите в приложение снова." }
        if status == 403 {
            if code == "USER_BLOCKED" { return "Доступ к приложению отозван." }
            switch requiredPermission {
            case "news.view": return "Нет права просматривать новости в админке."
            case "news.edit": return "Нет права редактировать новости."
            case "news.publish": return "Нет права публиковать или снимать новости."
            default: return "Нет доступа к этой операции."
            }
        }
        if let message, !message.isEmpty { return message }
        if status == 409 { return "Запись изменилась. Сверьте актуальную версию." }
        if status == 404 { return "Новость больше недоступна." }
        if status == 413 { return "Файл или запрос превышает допустимый размер." }
        if status == 400 { return "Проверьте поля новости и повторите." }
        return "Сервер вернул ошибку (\(status))."
    }
}

struct NewsPublication {
    let id: String
    let revision: Int
    let date: Date?
    let key = UUID()
}

enum NewsSearchError: LocalizedError {
    case unavailable
    case queryTooLong

    var errorDescription: String? {
        switch self {
        case .unavailable: "Сервер пока не поддерживает поиск по новостям."
        case .queryTooLong: "Сократите запрос до 160 символов."
        }
    }
}

struct NewsAPI {
    typealias Transport = (
        URL, String, [String: Any]?, String, [String: String], (any URLSessionTaskDelegate)?
    ) async throws -> (Data, HTTPURLResponse)

    private let origin: URL
    private let token: String?
    private let transport: Transport?
    let cache: NewsReaderCache?
    private static let readerPath = "/api/v2/news"
    private static let adminPath = "/api/v2/admin/news"

    init(config: AppConfig = AppConfig(), token: String?, cache: NewsReaderCache? = nil, transport: Transport? = nil) {
        origin = AppConfig.configuredURL(config.lumaWorkAPIOrigin)
        self.token = token
        self.transport = transport
        self.cache = cache
    }

    func feed(cursor: String?) async throws -> NewsPage<NewsSummary> {
        try await readerRequest {
            let page: NewsPage<NewsSummary> = try await request(Self.readerPath, query: pageQuery(cursor: cursor))
            return page
        } save: { cache?.store($0, marksFeed: cursor == nil, since: $1) }
    }

    func search(_ query: String, cursor: String?) async throws -> NewsPage<NewsSummary> {
        guard query.unicodeScalars.count <= 160 else { throw NewsSearchError.queryTooLong }
        return try await readerRequest {
            do {
                let page: NewsPage<NewsSummary> = try await request(
                    Self.readerPath, query: pageQuery(cursor: cursor) + [URLQueryItem(name: "q", value: query)]
                )
                guard page.searchQuery == query else { throw NewsSearchError.unavailable }
                return page
            } catch let error as NewsAPIError where error.status == 400 && error.code == "VALIDATION_ERROR" {
                throw NewsSearchError.unavailable
            }
        } save: { cache?.store($0, marksFeed: false, since: $1) }
    }

    func article(_ id: String, cacheBody: Bool = true) async throws -> NewsArticle {
        try await readerRequest(articleID: id) {
            let response: NewsDetail<NewsArticle> = try await request("\(Self.readerPath)/\(try pathID(id))")
            guard response.item.id == id else { throw URLError(.cannotDecodeContentData) }
            return response.item
        } save: { item, _ in cache?.store(item, cacheBody: cacheBody) }
    }

    private func readerRequest<T>(
        articleID: String? = nil, load: () async throws -> T, save: (T, NewsReaderCache.Checkpoint?) -> Void
    ) async throws -> T {
        let checkpoint = cache?.checkpoint
        if let checkpoint { try cache?.validate(checkpoint) }
        do {
            let value = try await load()
            if let checkpoint { try cache?.validate(checkpoint, articleID: articleID) }
            save(value, checkpoint)
            return value
        } catch let error as NewsAPIError {
            if let checkpoint { try cache?.validate(checkpoint) }
            if error.status == 401 || error.code == "USER_BLOCKED" || (error.status == 403 && articleID == nil) {
                cache?.revoke()
            } else if let articleID, error.status == 403 || (error.isMissing && error.code == "NEWS_NOT_FOUND") {
                if let checkpoint { try cache?.validate(checkpoint, articleID: articleID) }
                cache?.remove(articleID)
            }
            throw error
        }
    }

    func adminList(status: NewsStatus?, cursor: String?) async throws -> NewsPage<AdminNewsSummary> {
        var query = pageQuery(cursor: cursor)
        if let status { query.append(URLQueryItem(name: "status", value: status.rawValue)) }
        return try await request(Self.adminPath, query: query)
    }

    func adminArticle(_ id: String) async throws -> AdminNewsArticle {
        try await adminMutation("\(try pathID(id))", method: "GET")
    }

    func create(title: String?, text: String) async throws -> AdminNewsArticle {
        var body: [String: Any] = ["text": text]
        if let title { body["title"] = title }
        return try await adminMutation(method: "POST", body: body)
    }

    func update(_ item: AdminNewsArticle, changes: [String: Any]) async throws -> AdminNewsArticle {
        try await adminMutation(try pathID(item.id), method: "PATCH", body: changes, revision: item.revision)
    }

    func putCover(
        _ item: AdminNewsArticle,
        data: Data,
        mimeType: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> AdminNewsArticle {
        try await adminMutation(
            "\(try pathID(item.id))/cover", method: "PUT",
            body: ["mimeType": mimeType, "base64": data.base64EncodedString()],
            revision: item.revision, delegate: NewsRequestDelegate(report: onProgress)
        )
    }

    func publish(_ publication: NewsPublication) async throws -> AdminNewsArticle {
        var body: [String: Any] = ["mode": publication.date == nil ? "now" : "manual"]
        if let date = publication.date {
            body["publishedAt"] = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        }
        return try await adminMutation(
            "\(try pathID(publication.id))/publish", method: "POST", body: body,
            revision: publication.revision, key: publication.key
        )
    }

    func unpublish(_ item: AdminNewsArticle) async throws -> AdminNewsArticle {
        let updated = try await adminMutation("\(try pathID(item.id))/unpublish", method: "POST", revision: item.revision)
        if updated.status == .draft { cache?.remove(item.id) }
        return updated
    }

    func cover(_ cover: NewsCover, for id: String, admin: Bool) async throws -> Data {
        let root = admin ? Self.adminPath : Self.readerPath
        let expected = "\(root)/\(try pathID(id).lowercased())/cover/\(try pathID(cover.id).lowercased())"
        guard cover.url == expected else { throw URLError(.badURL) }
        if admin { return try await raw(cover.url, headers: ["Accept": "image/webp"]) }
        if let data = cache?.image(for: cover, articleID: id) { return data }
        return try await readerRequest(articleID: id) {
            try await raw(cover.url, headers: ["Accept": "image/webp"])
        } save: { data, _ in cache?.storeImage(data, for: cover, articleID: id) }
    }

    private func adminMutation(
        _ suffix: String? = nil, method: String, body: [String: Any]? = nil,
        revision: Int? = nil, key: UUID? = nil, delegate: (any URLSessionTaskDelegate)? = nil
    ) async throws -> AdminNewsArticle {
        var headers: [String: String] = [:]
        if let revision { headers["X-News-Revision"] = String(revision) }
        if let key { headers["Idempotency-Key"] = key.uuidString.lowercased() }
        let path = suffix.map { "\(Self.adminPath)/\($0)" } ?? Self.adminPath
        let result: NewsDetail<AdminNewsArticle> = try await request(
            path, method: method, body: body, headers: headers, delegate: delegate
        )
        return result.item
    }

    private func request<T: Decodable>(
        _ path: String, query: [URLQueryItem] = [], method: String = "GET",
        body: [String: Any]? = nil, headers: [String: String] = [:], delegate: (any URLSessionTaskDelegate)? = nil
    ) async throws -> T {
        let data = try await raw(path, query: query, method: method, body: body, headers: headers, delegate: delegate)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            return try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value)
        }
        return try decoder.decode(T.self, from: data)
    }

    private func raw(
        _ path: String, query: [URLQueryItem] = [], method: String = "GET",
        body: [String: Any]? = nil, headers: [String: String] = [:], delegate: (any URLSessionTaskDelegate)? = nil
    ) async throws -> Data {
        guard let token, !token.isEmpty else { throw NewsAPIError(status: 401, code: nil, message: nil, requiredPermission: nil) }
        guard var components = URLComponents(url: origin, resolvingAgainstBaseURL: false),
              components.host != nil else { throw URLError(.badURL) }
        components.path = path
        // URLComponents otherwise leaves literal plus signs in query values.
        components.queryItems = query.isEmpty ? nil : query
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        components.fragment = nil
        guard let url = components.url else { throw URLError(.badURL) }
        let (data, response): (Data, HTTPURLResponse)
        if let transport {
            (data, response) = try await transport(url, method, body, token, headers, delegate)
        } else {
            (data, response) = try await HTTPClient().rawRequest(
                url, method: method, body: body, authToken: token, headers: headers,
                timeoutInterval: delegate == nil ? 20 : 60, delegate: delegate ?? NewsRequestDelegate(),
                reportsUploadProgress: delegate != nil
            )
        }
        guard (200..<300).contains(response.statusCode) else {
            let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
            throw NewsAPIError(
                status: response.statusCode, code: body?.error, message: body?.message,
                requiredPermission: body?.requiredPermission
            )
        }
        return data
    }

    private func pageQuery(cursor: String?) -> [URLQueryItem] {
        cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? []
    }

    private func pathID(_ id: String) throws -> String {
        guard UUID(uuidString: id) != nil else { throw URLError(.badURL) }
        return id
    }

    private struct ErrorBody: Decodable {
        let error: String
        let message: String?
        let requiredPermission: String?
    }
}

private final class NewsRequestDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let report: (@Sendable (Double) -> Void)?

    init(report: (@Sendable (Double) -> Void)? = nil) {
        self.report = report
    }

    nonisolated func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    nonisolated func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        guard totalBytesExpectedToSend > 0 else { return }
        report?(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }
}
