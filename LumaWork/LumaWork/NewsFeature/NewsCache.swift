import CryptoKit
import Foundation
import Observation

@Observable
final class NewsReaderCache {
    private struct Snapshot: Codable, Equatable {
        var summaries: [String: NewsSummary] = [:]
        var articles: [String: NewsArticle] = [:]
        var hasFeed = false
    }

    struct Checkpoint {
        fileprivate let session: Int
        fileprivate let invalidation: Int
    }

    private struct ArticleInvalidation {
        let version: Int
        var isUnavailable: Bool
    }

    private static let coverLimit = 24 * 1024 * 1024
    private static let coverCountLimit = 128
    private let contentDirectory: URL
    private let coverDirectory: URL
    private var snapshot: Snapshot
    private var invalidatedArticles: [String: ArticleInvalidation] = [:]
    private(set) var accessRevoked = false
    @ObservationIgnored private var active = true
    @ObservationIgnored private var sessionVersion = 0
    @ObservationIgnored private var invalidationVersion = 0

    var checkpoint: Checkpoint { Checkpoint(session: sessionVersion, invalidation: invalidationVersion) }

    init(accountID: String, root: URL = .applicationSupportDirectory, images: URL = .cachesDirectory) {
        (contentDirectory, coverDirectory) = Self.directories(accountID: accountID, root: root, images: images)
        let file = contentDirectory.appending(path: "feed.json")
        snapshot = (try? JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))) ?? Snapshot()
    }

    var summaries: [NewsSummary] { snapshot.summaries.values.sorted(by: Self.newestFirst) }
    var hasFeed: Bool { snapshot.hasFeed }

    static func newestFirst(_ lhs: NewsSummary, _ rhs: NewsSummary) -> Bool {
        if lhs.publishedAt != rhs.publishedAt { return lhs.publishedAt > rhs.publishedAt }
        return lhs.id > rhs.id
    }

    func article(_ id: String) -> NewsArticle? { snapshot.articles[id] }

    func isUnavailable(_ id: String) -> Bool { accessRevoked || invalidatedArticles[id]?.isUnavailable == true }

    func search(_ query: String) -> [NewsSummary] {
        let terms = query.split(whereSeparator: \.isWhitespace)
        return summaries.filter { item in
            let fields = [item.title, item.textPreview, snapshot.articles[item.id]?.text].compactMap { $0 }
            return terms.allSatisfy { term in
                fields.contains { $0.range(of: term, options: .caseInsensitive) != nil }
            }
        }
    }

    func store(_ page: NewsPage<NewsSummary>, marksFeed: Bool, since checkpoint: Checkpoint? = nil) {
        var updated = snapshot
        if marksFeed { updated.hasFeed = true }
        for item in page.items {
            if let checkpoint, wasInvalidated(item.id, since: checkpoint) { continue }
            invalidatedArticles[item.id]?.isUnavailable = false
            if let prior = updated.summaries.updateValue(item, forKey: item.id), prior.cover != item.cover {
                removeCovers(for: item.id, keeping: item.cover?.id)
            }
        }
        accessRevoked = false
        save(updated)
    }

    func store(_ article: NewsArticle, cacheBody: Bool) {
        var updated = snapshot
        let prior = updated.summaries[article.id]
        let summary = NewsSummary(
            id: article.id, title: article.title, cover: article.cover,
            textPreview: article.title == nil ? prior?.textPreview ?? NewsText.preview(article.text) : nil,
            publishedAt: article.publishedAt
        )
        if prior?.cover != article.cover { removeCovers(for: article.id, keeping: article.cover?.id) }
        updated.summaries[article.id] = summary
        if cacheBody || updated.articles[article.id] != nil { updated.articles[article.id] = article }
        invalidatedArticles[article.id]?.isUnavailable = false
        accessRevoked = false
        save(updated)
    }

    func remove(_ id: String) {
        guard active else { return }
        invalidationVersion += 1
        invalidatedArticles[id] = ArticleInvalidation(version: invalidationVersion, isUnavailable: true)
        var updated = snapshot
        updated.summaries[id] = nil
        updated.articles[id] = nil
        save(updated, removingPrivateData: true)
        removeCovers(for: id)
    }

    func validate(_ checkpoint: Checkpoint, articleID: String? = nil) throws {
        try Task.checkCancellation()
        guard active, sessionVersion == checkpoint.session else { throw CancellationError() }
        if let articleID, wasInvalidated(articleID, since: checkpoint) { throw CancellationError() }
    }

    private func wasInvalidated(_ id: String, since checkpoint: Checkpoint) -> Bool {
        (invalidatedArticles[id]?.version ?? 0) > checkpoint.invalidation
    }

    func revoke() {
        guard active else { return }
        sessionVersion += 1
        accessRevoked = true
        invalidatedArticles.removeAll()
        snapshot = Snapshot()
        Self.delete(contentDirectory, coverDirectory)
    }

    func close() {
        revoke()
        active = false
    }

    static func clear(accountID: String) {
        let (content, covers) = directories(accountID: accountID, root: .applicationSupportDirectory, images: .cachesDirectory)
        delete(content, covers)
    }

    func image(for cover: NewsCover, articleID: String) -> Data? {
        guard active, !isUnavailable(articleID), let file = coverFile(cover.id, articleID: articleID),
              let data = try? Data(contentsOf: file) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    func storeImage(_ data: Data, for cover: NewsCover, articleID: String) {
        guard active, !isUnavailable(articleID), snapshot.summaries[articleID]?.cover?.id == cover.id,
              data.count <= Self.coverLimit, let file = coverFile(cover.id, articleID: articleID) else { return }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        do {
            try FileManager.default.createDirectory(at: coverDirectory, withIntermediateDirectories: true)
            let existing = try FileManager.default.contentsOfDirectory(at: coverDirectory, includingPropertiesForKeys: Array(keys))
                .filter { $0 != file }
                .map { url in (url, try url.resourceValues(forKeys: keys)) }
                .sorted { ($0.1.contentModificationDate ?? .distantPast) < ($1.1.contentModificationDate ?? .distantPast) }
            var availableBytes = Self.coverLimit - existing.reduce(0) { $0 + ($1.1.fileSize ?? 0) }
            var availableSlots = Self.coverCountLimit - existing.count
            for (url, values) in existing {
                if availableBytes >= data.count, availableSlots > 0 { break }
                try FileManager.default.removeItem(at: url)
                availableBytes += values.fileSize ?? 0
                availableSlots += 1
            }
            try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { /* The cover remains usable for the current view. */ }
    }

    private func save(_ updated: Snapshot, removingPrivateData: Bool = false) {
        guard updated != snapshot else { return }
        snapshot = updated
        do {
            try FileManager.default.createDirectory(at: contentDirectory, withIntermediateDirectories: true)
            var directory = contentDirectory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            try JSONEncoder().encode(snapshot).write(
                to: directory.appending(path: "feed.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            )
        } catch {
            if removingPrivateData { try? FileManager.default.removeItem(at: contentDirectory) }
        }
    }

    private func coverFile(_ coverID: String, articleID: String) -> URL? {
        guard UUID(uuidString: articleID) != nil, UUID(uuidString: coverID) != nil else { return nil }
        return coverDirectory.appending(path: "\(articleID.lowercased())-\(coverID.lowercased()).webp")
    }

    private func removeCovers(for articleID: String, keeping coverID: String? = nil) {
        guard UUID(uuidString: articleID) != nil else { return }
        let keep = coverID.flatMap { coverFile($0, articleID: articleID) }
        let files = (try? FileManager.default.contentsOfDirectory(at: coverDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix(articleID.lowercased() + "-") && file != keep {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func directories(accountID: String, root: URL, images: URL) -> (URL, URL) {
        let key = SHA256.hash(data: Data(accountID.utf8)).map { String(format: "%02x", $0) }.joined()
        return (root.appending(path: "News/\(key)"), images.appending(path: "NewsCovers/\(key)"))
    }

    private static func delete(_ content: URL, _ covers: URL) {
        try? FileManager.default.removeItem(at: content)
        try? FileManager.default.removeItem(at: covers)
    }
}
