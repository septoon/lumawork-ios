import ImageIO
import Observation
import SwiftUI

@Observable
final class NewsPageStore<Item: Decodable & Identifiable> {
    typealias Load = (String?) async throws -> NewsPage<Item>

    private(set) var items: [Item] = []
    private(set) var nextCursor: String?
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var hasLoaded = false
    private var generation = 0

    func reload(clear: Bool = false, using load: Load) async {
        generation += 1
        let current = generation
        if clear {
            items = []
            nextCursor = nil
            hasLoaded = false
        }
        isLoading = true
        error = nil
        defer { if current == generation { isLoading = false } }
        do {
            let page = try await load(nil)
            try Task.checkCancellation()
            guard current == generation else { return }
            items = []
            append(page)
            hasLoaded = true
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func loadMore(using load: Load) async {
        guard !isLoading, let cursor = nextCursor else { return }
        let current = generation
        isLoading = true
        error = nil
        defer { if current == generation { isLoading = false } }
        do {
            let page = try await load(cursor)
            try Task.checkCancellation()
            guard current == generation else { return }
            append(page)
            if nextCursor == cursor { nextCursor = nil }
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            if let error = error as? NewsAPIError, error.isInvalidCursor {
                await reload(using: load)
            } else {
                self.error = error.localizedDescription
            }
        }
    }

    private func append(_ page: NewsPage<Item>) {
        var seen = Set(items.map(\.id))
        items.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
        nextCursor = page.nextCursor
    }
}

enum NewsCoverDecoding {
    nonisolated static func thumbnail(_ data: Data, maxPixels: Int) async throws -> UIImage {
        try await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: maxPixels
                  ] as CFDictionary) else { throw URLError(.cannotDecodeContentData) }
            return UIImage(cgImage: image)
        }.value
    }
}

private final class NewsFeedCovers {
    private let loaded = NSCache<NSString, NSData>()
    private var requests: [String: Task<Data, Error>] = [:]

    init() {
        loaded.totalCostLimit = 16 * 1024 * 1024
    }

    func data(for cover: NewsCover, articleID: String, api: NewsAPI) async throws -> Data {
        let key = cover.url
        if let data = loaded.object(forKey: key as NSString) { return data as Data }
        if let request = requests[key] { return try await request.value }
        let request = Task { try await api.cover(cover, for: articleID, admin: false) }
        requests[key] = request
        defer { requests[key] = nil }
        let data = try await request.value
        loaded.setObject(data as NSData, forKey: key as NSString, cost: data.count)
        return data
    }
}

struct NewsListStatus: View {
    let isLoading: Bool
    let isEmpty: Bool
    let error: String?
    let hasMore: Bool
    let emptyTitle: String
    let retry: () -> Void
    let loadMore: () -> Void

    var body: some View {
        if isLoading {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .accessibilityLabel("Загрузка новостей")
        } else if let error {
            VStack(spacing: 10) {
                Text(error)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(AppTheme.mutedTint)
                Button("Повторить", action: retry)
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        } else if isEmpty && !hasMore {
            ContentUnavailableView(emptyTitle, systemImage: "newspaper")
        } else if hasMore {
            Button("Загрузить ещё", action: loadMore)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
    }
}

struct NewsFeedScreen: View {
    let api: NewsAPI
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var transition
    @State private var page = NewsPageStore<NewsSummary>()
    @State private var covers = NewsFeedCovers()
    @State private var selection: Selection?
    @State private var fadeSelection: Selection?
    @State private var staleCovers: Set<String> = []
    @State private var reloadOnReturn = false

    private struct Selection: Identifiable, Hashable {
        let summary: NewsSummary
        let image: UIImage?
        var id: String { summary.id }

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    var body: some View {
        feed
        .background(AppTheme.background.ignoresSafeArea())
        .navigationTitle("Лента новостей")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $fadeSelection, onDismiss: refreshIfStale) { selection in
            NewsFadeArticle(close: { setFadeSelection(nil) }) { close in
                detail(selection, close: close)
            }
        }
        .navigationDestination(item: $selection) { selection in
            detail(selection)
                .navigationBarBackButtonHidden(true)
                .overlay(alignment: .leading) {
                    NewsArticleSwipeEdge { self.selection = nil }
                }
                .accessibilityAction(.escape) { self.selection = nil }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        ModalCloseButton { self.selection = nil }
                    }
                }
                .navigationTransition(.zoom(sourceID: selection.id, in: transition))
        }
        .task {
            if !page.hasLoaded, !page.isLoading { await reload() }
        }
        .onChange(of: selection) { _, selection in
            if selection == nil { refreshIfStale() }
        }
    }

    private var feed: some View {
        ScrollView {
            LazyVStack(spacing: 28) {
                ForEach(page.items) { item in
                    NewsFeedRow(item: item, api: api, covers: covers) { image in
                        let chosen = Selection(summary: item, image: image)
                        if reduceMotion {
                            setFadeSelection(chosen)
                        } else {
                            selection = chosen
                        }
                    } onMissingCover: {
                        guard let cover = item.cover, staleCovers.insert(cover.id).inserted else { return }
                        reloadOnReturn = true
                        if !page.isLoading { refreshIfStale() }
                    }
                    .matchedTransitionSource(id: item.id, in: transition) { source in
                        source.clipShape(RoundedRectangle(cornerRadius: NewsCard.cornerRadius))
                    }
                }
                if page.hasLoaded || page.isLoading || page.error != nil {
                    NewsListStatus(
                        isLoading: page.isLoading, isEmpty: page.items.isEmpty, error: page.error,
                        hasMore: page.nextCursor != nil, emptyTitle: "Пока нет новостей",
                        retry: { Task { await reload() } },
                        loadMore: { Task { await page.loadMore(using: api.feed) } }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: 660)
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            guard !page.isLoading else { return }
            // SwiftUI can cancel the refresh action when the pull indicator retracts.
            await Task {
                staleCovers.removeAll()
                await reload()
            }.value
        }
        .onChange(of: page.isLoading) { _, loading in
            if !loading { refreshIfStale() }
        }
    }

    private func detail(_ selection: Selection, close: (() -> Void)? = nil) -> some View {
        NewsArticleScreen(summary: selection.summary, initialImage: selection.image, api: api, covers: covers, close: close) {
            reloadOnReturn = true
        }
    }

    private func reload() async {
        await page.reload(using: api.feed)
    }

    private func setFadeSelection(_ selection: Selection?) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { fadeSelection = selection }
    }

    private func refreshIfStale() {
        guard reloadOnReturn, selection == nil, fadeSelection == nil else { return }
        reloadOnReturn = false
        Task { await reload() }
    }
}

/// Confine the gesture to the left edge so it doesn't compete with article links or scrolling elsewhere.
private struct NewsArticleSwipeEdge: View {
    let dismiss: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 24)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 18).onEnded { value in
                let offset = value.translation
                guard offset.width > max(55, abs(offset.height) * 2) else { return }
                dismiss()
            })
            .accessibilityHidden(true)
    }
}

private struct NewsFadeArticle<Content: View>: View {
    let close: () -> Void
    @ViewBuilder let content: (@escaping () -> Void) -> Content
    @State private var isVisible = false
    @State private var isClosing = false

    var body: some View {
        content(dismiss)
            .opacity(isVisible ? 1 : 0)
            .presentationBackground(.clear)
            .accessibilityAction(.escape, dismiss)
            .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
                if value.startLocation.x < 20,
                   value.translation.width > max(55, abs(value.translation.height) * 2) { dismiss() }
            })
            .onAppear { withAnimation(.easeInOut(duration: 0.2)) { isVisible = true } }
    }

    private func dismiss() {
        guard !isClosing else { return }
        isClosing = true
        withAnimation(.easeInOut(duration: 0.2)) { isVisible = false } completion: { close() }
    }
}

private struct NewsFeedRow: View {
    let item: NewsSummary
    let api: NewsAPI
    let covers: NewsFeedCovers
    let open: (UIImage?) -> Void
    let onMissingCover: () -> Void
    @State private var image: UIImage?
    @State private var imageID: String?

    var body: some View {
        Button { open(displayedImage) } label: {
            NewsCard(
                headline: item.title ?? item.textPreview ?? "",
                publishedAt: item.publishedAt, hasCover: item.cover != nil, image: displayedImage
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("news-card-\(item.id)")
        .task(id: item.cover?.id) {
            guard let cover = item.cover, imageID != cover.id else { return }
            do {
                let data = try await covers.data(for: cover, articleID: item.id, api: api)
                let decoded = try await NewsCoverDecoding.thumbnail(data, maxPixels: 950)
                try Task.checkCancellation()
                image = decoded
                imageID = cover.id
            } catch let error as NewsAPIError where error.isMissing && !Task.isCancelled {
                onMissingCover()
            } catch {
                // A failed cover does not prevent opening or reading the article.
            }
        }
    }

    private var displayedImage: UIImage? { imageID == item.cover?.id ? image : nil }
}

private struct NewsArticleScreen: View {
    let summary: NewsSummary
    let initialImage: UIImage?
    let api: NewsAPI
    let covers: NewsFeedCovers
    let close: (() -> Void)?
    let onStale: () -> Void
    @State private var article: NewsArticle?
    @State private var image: UIImage?
    @State private var imageID: String?
    @State private var error: String?
    @State private var coverError = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            articleScroll
                .ignoresSafeArea(.container, edges: cover == nil ? [] : .top)
            if let close {
                ModalCloseButton(action: close)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .frame(minWidth: 44, minHeight: 44)
                    .padding(.trailing, 12)
            }
        }
        .background(AppTheme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackgroundVisibility(cover == nil ? .automatic : .hidden, for: .navigationBar)
        .task { if article == nil { await load() } }
    }

    private var articleScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                NewsArticleContent(
                    title: article?.title ?? (article == nil ? summary.title : nil), text: article?.text ?? "",
                    image: imageID == cover?.id && imageID != nil ? image : (cover?.id == summary.cover?.id ? initialImage : nil),
                    coverRatio: cover.map { Double($0.width) / Double($0.height) }, edgeToEdgeCover: true
                )
                if let error {
                    VStack(spacing: 10) {
                        Text(error)
                            .multilineTextAlignment(.center)
                        Button("Повторить") { Task { await load() } }
                            .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal)
                } else if article == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Загрузка новости")
                } else if coverError {
                    Button("Повторить загрузку фото") { Task { await load() } }
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(.top, cover == nil ? (close == nil ? 4 : 48) : 0)
        }
    }

    private var cover: NewsCover? { article == nil ? summary.cover : article?.cover }

    private func load() async {
        error = nil
        coverError = false
        do {
            let item = try await api.article(summary.id)
            try Task.checkCancellation()
            article = item
            if item.cover?.id != summary.cover?.id { onStale() }
            if let cover = item.cover {
                do {
                    try await loadCover(cover)
                } catch let error as NewsAPIError where error.isMissing {
                    onStale()
                    let current = try await api.article(summary.id)
                    try Task.checkCancellation()
                    article = current
                    if let cover = current.cover, cover.id != item.cover?.id {
                        try await loadCover(cover)
                    } else {
                        coverError = current.cover != nil
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    coverError = true
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            if (error as? NewsAPIError)?.isMissing == true {
                onStale()
                article = nil
            }
            self.error = error.localizedDescription
        }
    }

    private func loadCover(_ cover: NewsCover) async throws {
        guard imageID != cover.id else { return }
        let data = try await covers.data(for: cover, articleID: summary.id, api: api)
        let decoded = try await NewsCoverDecoding.thumbnail(data, maxPixels: 1800)
        try Task.checkCancellation()
        image = decoded
        imageID = cover.id
    }
}
