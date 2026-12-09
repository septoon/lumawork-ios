import ImageIO
import Observation
import UIKit
import UniformTypeIdentifiers

struct NewsPickedCover {
    let data: Data
    let mimeType: String
    let preview: UIImage

    nonisolated static func validate(_ data: Data) async throws -> Self {
        try await Task.detached(priority: .userInitiated) {
            guard data.count <= 4 * 1024 * 1024 else { throw CoverError.tooLarge }
            let formats = [UTType.jpeg.identifier: "image/jpeg", UTType.png.identifier: "image/png", UTType.webP.identifier: "image/webp"]
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let type = CGImageSourceGetType(source) as String?,
                  let mimeType = formats[type], CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0 else { throw CoverError.invalid }
            guard width <= 8192, height <= 8192, width * height <= 40_000_000 else { throw CoverError.dimensions }
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1200
            ] as CFDictionary), CGImageSourceGetStatus(source) == .statusComplete else { throw CoverError.invalid }
            return Self(data: data, mimeType: mimeType, preview: UIImage(cgImage: image))
        }.value
    }

    enum CoverError: LocalizedError {
        case invalid, tooLarge, dimensions

        var errorDescription: String? {
            switch self {
            case .invalid: "Выберите статичное изображение JPEG, PNG или WebP."
            case .tooLarge: "Фото должно занимать не более 4 МиБ."
            case .dimensions: "Выберите фото до 8192 пикселей по каждой стороне и до 40 мегапикселей."
            }
        }
    }
}

@Observable
final class AdminNewsEditorStore {
    enum CoverChange {
        case unchanged, remove, replace(NewsPickedCover)
    }

    struct CreateAttempt {
        let title: String?
        let text: String

        func matches(_ item: AdminNewsArticle) -> Bool {
            item.status == .draft && item.title == title && item.text.utf8.elementsEqual(text.utf8)
        }
    }

    private let api: NewsAPI
    private let initialID: String?
    private(set) var item: AdminNewsArticle?
    private(set) var coverChange = CoverChange.unchanged
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var uploadProgress: Double?
    private(set) var pendingPublication: NewsPublication?
    private(set) var uncertainCreate: CreateAttempt?
    private(set) var needsReview = false
    private(set) var latest: AdminNewsArticle?
    private(set) var notice: String?
    var error: String?
    var title = ""
    var text = ""

    init(api: NewsAPI, id: String?) {
        self.api = api
        self.initialID = id
    }

    var isReady: Bool { initialID == nil || item != nil }
    var isDraft: Bool { item?.status != .published }
    var showsCover: Bool {
        switch coverChange {
        case .unchanged: item?.cover != nil
        case .remove: false
        case .replace: true
        }
    }
    var chosenCover: NewsPickedCover? {
        if case .replace(let cover) = coverChange { return cover }
        return nil
    }
    var normalizedTitle: String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
    var hasChanges: Bool {
        if case .unchanged = coverChange {} else { return true }
        return normalizedTitle != item?.title || !text.utf8.elementsEqual((item?.text ?? "").utf8)
    }
    var validation: String? {
        if title.unicodeScalars.count > 160 { return "Заголовок должен содержать не более 160 символов." }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Введите текст новости." }
        if text.unicodeScalars.count > 20_000 { return "Текст должен содержать не более 20 000 символов." }
        return nil
    }

    func load() async {
        guard let initialID, item == nil, !isLoading else { return }
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let result = try await api.adminArticle(initialID)
            try Task.checkCancellation()
            adopt(result)
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func removeCover() {
        coverChange = item?.cover == nil ? .unchanged : .remove
        notice = nil
    }

    func replaceCover(_ cover: NewsPickedCover) {
        coverChange = .replace(cover)
        notice = nil
    }

    @discardableResult
    func save() async -> Bool {
        guard !isSaving, isDraft, !needsReview, uncertainCreate == nil, pendingPublication == nil else { return false }
        if let validation {
            error = validation
            return false
        }
        isSaving = true
        notice = nil
        error = nil
        defer {
            isSaving = false
            uploadProgress = nil
        }
        do {
            if let item {
                var changes: [String: Any] = [:]
                if item.title != normalizedTitle { changes["title"] = normalizedTitle == nil ? NSNull() as Any : title }
                if !item.text.utf8.elementsEqual(text.utf8) { changes["text"] = text }
                if case .remove = coverChange { changes["cover"] = NSNull() }
                if !changes.isEmpty {
                    adopt(try await api.update(item, changes: changes))
                    if case .remove = coverChange { coverChange = .unchanged }
                }
            } else {
                let attempt = CreateAttempt(title: normalizedTitle, text: text)
                do {
                    adopt(try await api.create(title: attempt.title == nil ? nil : title, text: attempt.text))
                } catch {
                    if (error as? NewsAPIError)?.mayHaveCommitted != false {
                        uncertainCreate = attempt
                    }
                    throw error
                }
            }
            if let item, let chosenCover {
                uploadProgress = 0
                let result = try await api.putCover(item, data: chosenCover.data, mimeType: chosenCover.mimeType) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, let previous = self.uploadProgress else { return }
                        self.uploadProgress = max(previous, min(progress, 1))
                    }
                }
                adopt(result)
                coverChange = .unchanged
            }
            notice = "Черновик сохранён."
            return true
        } catch {
            await handle(error)
            return false
        }
    }

    func useRecoveredDraft(_ id: String) async -> Bool {
        guard let attempt = uncertainCreate, !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            let recovered = try await api.adminArticle(id)
            guard attempt.matches(recovered) else {
                error = "Выбранный черновик отличается от отправленного. Выберите подходящую запись."
                return false
            }
            item = recovered
            uncertainCreate = nil
            error = nil
            notice = "Черновик найден. Можно продолжить сохранение."
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func allowNewDraft() {
        uncertainCreate = nil
        error = nil
    }

    func publish(saved: AdminNewsArticle, date: Date?) async {
        guard item?.id == saved.id, item?.revision == saved.revision, !needsReview else { return }
        let request = pendingPublication ?? NewsPublication(id: saved.id, revision: saved.revision, date: date)
        guard !isSaving else { return }
        pendingPublication = request
        isSaving = true
        notice = nil
        error = nil
        defer { isSaving = false }
        do {
            adopt(try await api.publish(request))
            pendingPublication = nil
            notice = "Новость опубликована."
        } catch {
            if (error as? NewsAPIError)?.mayHaveCommitted == false { pendingPublication = nil }
            await handle(error)
        }
    }

    func unpublish() async {
        guard let item, item.status == .published, !isSaving, !needsReview else { return }
        isSaving = true
        notice = nil
        error = nil
        defer { isSaving = false }
        do {
            let changed = try await api.unpublish(item)
            merge(changed, keepingLocalChanges: true)
            notice = "Новость возвращена в черновики."
        } catch {
            await handle(error)
        }
    }

    func fetchLatest() async {
        guard let item else { return }
        do {
            latest = try await api.adminArticle(item.id)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func resolveConflict(keepingLocalChanges: Bool) {
        guard let latest else { return }
        merge(latest, keepingLocalChanges: keepingLocalChanges)
        needsReview = false
        self.latest = nil
        error = nil
        notice = keepingLocalChanges ? "Актуальная ревизия загружена. Проверьте поля перед сохранением." : nil
    }

    private func handle(_ error: Error) async {
        self.error = error.localizedDescription
        if (error as? NewsAPIError)?.isConflict == true {
            needsReview = true
            await fetchLatest()
        }
    }

    private func adopt(_ updated: AdminNewsArticle) {
        item = updated
        title = updated.title ?? ""
        text = updated.text
    }

    private func merge(_ updated: AdminNewsArticle, keepingLocalChanges: Bool) {
        let editedTitle = keepingLocalChanges && normalizedTitle != item?.title ? title : nil
        let editedText = keepingLocalChanges && !text.utf8.elementsEqual((item?.text ?? "").utf8) ? text : nil
        adopt(updated)
        if let editedTitle { title = editedTitle }
        if let editedText { text = editedText }
        if !keepingLocalChanges { coverChange = .unchanged }
    }
}
