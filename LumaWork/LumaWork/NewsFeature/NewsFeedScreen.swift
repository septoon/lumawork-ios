import ImageIO
import Observation
import SwiftUI

@Observable
final class NewsPageStore<Item: Decodable & Identifiable> {
    typealias Load = (String?) async throws -> NewsPage<Item>

    private(set) var items: [Item] = []
    private(set) var nextCursor: String?
    private(set) var isLoading = false
    private(set) var failure: Error?
    var error: String? { failure?.localizedDescription }
    private var generation = 0

    func reload(clear: Bool = false, using load: Load) async {
        generation += 1
        let current = generation
        if clear {
            items = []
            nextCursor = nil
        }
        isLoading = true
        failure = nil
        defer { if current == generation { isLoading = false } }
        do {
            let page = try await load(nil)
            try Task.checkCancellation()
            guard current == generation else { return }
            items = []
            append(page)
        } catch {
            guard current == generation, !Task.isCancelled, !(error is CancellationError) else { return }
            failure = error
        }
    }

    func loadMore(using load: Load) async {
        guard !isLoading, let cursor = nextCursor else { return }
        let current = generation
        isLoading = true
        failure = nil
        defer { if current == generation { isLoading = false } }
        do {
            let page = try await load(cursor)
            try Task.checkCancellation()
            guard current == generation else { return }
            append(page)
            if nextCursor == cursor { nextCursor = nil }
        } catch {
            guard current == generation, !Task.isCancelled, !(error is CancellationError) else { return }
            if let error = error as? NewsAPIError, error.isInvalidCursor {
                await reload(using: load)
            } else {
                failure = error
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
    private var requests: [String: Task<Data, Error>] = [:]

    func data(for cover: NewsCover, articleID: String, api: NewsAPI) async throws -> Data {
        let key = cover.url
        if let request = requests[key] { return try await request.value }
        let request = Task { try await api.cover(cover, for: articleID, admin: false) }
        requests[key] = request
        defer { requests[key] = nil }
        return try await request.value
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
    var haptics = false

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
                Button("Повторить") {
                    if haptics { AppHaptics.trigger() }
                    retry()
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        } else if isEmpty && !hasMore {
            ContentUnavailableView(emptyTitle, systemImage: "newspaper")
        } else if hasMore {
            Button("Загрузить ещё") {
                if haptics { AppHaptics.trigger() }
                loadMore()
            }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
    }
}

struct NewsFeedScreen: View {
    let api: NewsAPI
    let cache: NewsReaderCache
    @Environment(\.appIsOfflineMode) private var isOffline
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var transition
    @State private var page = NewsPageStore<NewsSummary>()
    @State private var searchPage = NewsPageStore<NewsSummary>()
    @State private var searchText = ""
    @State private var requestedQuery = ""
    @State private var completedInitialLoad = false
    @State private var feedBoundary: NewsSummary?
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
        searchableFeed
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
                        ModalCloseButton {
                            AppHaptics.trigger()
                            self.selection = nil
                        }
                    }
                }
                .navigationTransition(.zoom(sourceID: selection.id, in: transition))
        }
        .task(id: isOffline) {
            guard !isOffline, !page.isLoading else { return }
            await reload()
        }
        .task(id: SearchRequest(query: query, offline: isOffline)) {
            guard !query.isEmpty, !isOffline else { return }
            do { try await Task.sleep(for: .milliseconds(280)) } catch { return }
            await reloadSearch(query)
        }
        .onChange(of: selection) { _, selection in
            if selection == nil { refreshIfStale() }
        }
    }

    @ViewBuilder
    private var searchableFeed: some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            // SwiftUI puts toolbar search at the top on iPad.
            feed.safeAreaInset(edge: .bottom, spacing: 0) {
                NewsBottomSearchBar(text: $searchText)
                    .frame(maxWidth: 660)
                    .frame(height: 52)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        } else {
            feed.appNativeSearch(text: $searchText, prompt: "Поиск по новостям")
        }
    }

    private struct SearchRequest: Equatable {
        let query: String
        let offline: Bool
    }

    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSearching: Bool { !query.isEmpty }
    private var isLocalSearch: Bool {
        guard isSearching else { return false }
        if isOffline { return true }
        guard requestedQuery == query, let failure = searchPage.failure,
              case .network = AppErrorPresentation.classification(for: failure) else { return false }
        return true
    }

    private var visibleItems: [NewsSummary] {
        if !isSearching { return cache.summaries }
        if isLocalSearch { return cache.search(query) }
        guard requestedQuery == query else { return [] }
        return searchPage.items.filter { !cache.isUnavailable($0.id) }
    }

    private var showsSkeleton: Bool {
        !isSearching && !isOffline && !completedInitialLoad && !cache.hasFeed && visibleItems.isEmpty
    }

    private var feed: some View {
        ScrollView {
            LazyVStack(spacing: 28) {
                if isLocalSearch {
                    Text("Поиск по сохранённым новостям")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.mutedTint)
                        .multilineTextAlignment(.center)
                }
                if showsSkeleton {
                    NewsFeedSkeleton(reduceMotion: reduceMotion)
                }
                ForEach(visibleItems) { item in
                    NewsFeedRow(item: item, api: api, covers: covers) { image in
                        let chosen = Selection(summary: item, image: image)
                        if reduceMotion {
                            setFadeSelection(chosen)
                        } else {
                            selection = chosen
                        }
                    } onMissingCover: {
                        guard let cover = item.cover, staleCovers.insert(cover.id).inserted else { return }
                        Task { _ = try? await api.article(item.id, cacheBody: false) }
                    }
                    .matchedTransitionSource(id: item.id, in: transition) { source in
                        source.clipShape(RoundedRectangle(cornerRadius: NewsCard.cornerRadius))
                    }
                }
                if !showsSkeleton { listStatus }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: 660)
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            // SwiftUI can cancel the refresh action when the pull indicator retracts.
            await Task {
                if isSearching {
                    guard !searchPage.isLoading else { return }
                    await reloadSearch(query)
                } else {
                    guard !page.isLoading else { return }
                    staleCovers.removeAll()
                    await reload()
                }
            }.value
        }
        .onChange(of: page.isLoading) { _, loading in
            if !loading { refreshIfStale() }
        }
    }

    @ViewBuilder
    private var listStatus: some View {
        if isLocalSearch {
            if visibleItems.isEmpty { ContentUnavailableView.search(text: query) }
            if !isOffline {
                Button("Повторить онлайн-поиск") {
                    AppHaptics.trigger()
                    Task { await reloadSearch(query) }
                }
                .buttonStyle(.bordered)
            }
        } else if isSearching && requestedQuery != query {
            ProgressView()
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Поиск новостей")
        } else {
            let currentPage = isSearching ? searchPage : page
            let error = currentPage.error ?? (cache.accessRevoked ? "Доступ к новостям отозван." : offlineFeedError)
            NewsListStatus(
                isLoading: currentPage.isLoading && visibleItems.isEmpty,
                isEmpty: visibleItems.isEmpty, error: error,
                hasMore: currentPage.nextCursor != nil && !isOffline && !cache.accessRevoked && !currentPage.isLoading,
                emptyTitle: isSearching ? "Ничего не найдено" : "Пока нет новостей",
                retry: {
                    Task {
                        if isSearching { await reloadSearch(query) } else { await reload() }
                    }
                },
                loadMore: {
                    Task {
                        if isSearching {
                            let term = query
                            await searchPage.loadMore { try await api.search(term, cursor: $0) }
                        } else {
                            await page.loadMore(using: fetchFeed)
                        }
                    }
                },
                haptics: true
            )
        }
    }

    private var offlineFeedError: String? {
        guard isOffline, visibleItems.isEmpty, !cache.hasFeed else { return nil }
        return "Нет подключения к сети."
    }

    private func reloadSearch(_ term: String) async {
        guard !term.isEmpty else { return }
        requestedQuery = term
        await searchPage.reload(clear: true) { try await api.search(term, cursor: $0) }
    }

    private func detail(_ selection: Selection, close: (() -> Void)? = nil) -> some View {
        NewsArticleScreen(summary: selection.summary, initialImage: selection.image, api: api, cache: cache, covers: covers, close: close) {
            reloadOnReturn = true
        }
    }

    private func reload() async {
        await page.reload(using: fetchFeed)
        if !Task.isCancelled { completedInitialLoad = true }
    }

    private func fetchFeed(_ cursor: String?) async throws -> NewsPage<NewsSummary> {
        let cached = cache.summaries
        let lowerBound = cursor == nil ? nil : feedBoundary
        let result = try await api.feed(cursor: cursor)
        try Task.checkCancellation()
        feedBoundary = result.items.last ?? lowerBound
        let seen = Set(result.items.map(\.id))
        // A page boundary only determines which old IDs are worth checking individually.
        let omitted = cached.filter { item in
            if seen.contains(item.id) { return false }
            if let lowerBound, !NewsReaderCache.newestFirst(lowerBound, item) { return false }
            if result.nextCursor != nil, let last = result.items.last, NewsReaderCache.newestFirst(last, item) {
                return false
            }
            return true
        }
        for item in omitted {
            if Task.isCancelled || cache.accessRevoked { break }
            do {
                _ = try await api.article(item.id, cacheBody: false)
            } catch let error as NewsAPIError where error.isMissing || error.status == 403 {
                continue
            } catch {
                break
            }
        }
        return result
    }

    private func setFadeSelection(_ selection: Selection?) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { fadeSelection = selection }
    }

    private func refreshIfStale() {
        guard reloadOnReturn, !page.isLoading, selection == nil, fadeSelection == nil else { return }
        reloadOnReturn = false
        Task { await reload() }
    }
}

private struct NewsBottomSearchBar: UIViewRepresentable {
    @Binding var text: String

    func makeUIView(context: Context) -> UISearchBar {
        let bar = UISearchBar()
        bar.searchBarStyle = .minimal
        bar.placeholder = "Поиск по новостям"
        bar.delegate = context.coordinator
        return bar
    }

    func updateUIView(_ bar: UISearchBar, context: Context) {
        if bar.text != text { bar.text = text }
        context.coordinator.text = $text
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, UISearchBarDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            text.wrappedValue = searchText
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            searchBar.resignFirstResponder()
        }
    }
}

private struct NewsFeedSkeleton: View {
    let reduceMotion: Bool

    var body: some View {
        VStack(spacing: 28) {
            card(withCover: true)
            card(withCover: false)
        }
        .overlay {
            if !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    GeometryReader { geometry in
                        let fraction = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                        let width = geometry.size.width
                        LinearGradient(
                            colors: [.clear, AppTheme.backgroundColor.opacity(0.65), .clear],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .frame(width: width * 0.8)
                        .offset(x: width * (fraction * 1.8 - 0.8))
                    }
                }
                .mask {
                    VStack(spacing: 28) {
                        card(withCover: true)
                        card(withCover: false)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Загрузка новостей")
        .allowsHitTesting(false)
    }

    private func card(withCover: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if withCover { NewsCoverImage(image: nil) }
            VStack(alignment: .leading, spacing: 9) {
                line(width: 220, height: 18)
                line(width: 140, height: 18)
                HStack {
                    line(width: 58, height: 10)
                    Spacer()
                    line(width: 36, height: 10)
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 15)
        }
        .background(AppTheme.cardSurface)
        .clipShape(.rect(cornerRadius: NewsCard.cornerRadius))
    }

    private func line(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(AppTheme.ink.opacity(0.12))
            .frame(maxWidth: width)
            .frame(height: height)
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
        Button {
            AppHaptics.trigger()
            open(displayedImage)
        } label: {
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
    let cache: NewsReaderCache
    let covers: NewsFeedCovers
    let close: (() -> Void)?
    let onStale: () -> Void
    @Environment(\.appIsOfflineMode) private var isOffline
    private var article: NewsArticle? { cache.article(summary.id) }
    @State private var image: UIImage?
    @State private var imageID: String?
    @State private var error: String?
    @State private var coverError = false
    @State private var isLoading = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            articleScroll
                .ignoresSafeArea(.container, edges: cover == nil ? [] : .top)
            if let close {
                ModalCloseButton {
                    AppHaptics.trigger()
                    close()
                }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .frame(minWidth: 44, minHeight: 44)
                    .padding(.trailing, 12)
            }
        }
        .background(AppTheme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackgroundVisibility(cover == nil ? .automatic : .hidden, for: .navigationBar)
        .task(id: isOffline) {
            if isOffline {
                if article == nil { error = "Нет подключения к сети." }
            } else {
                await load()
            }
        }
        .task(id: cover?.id) {
            if let cover { await loadCover(cover) }
        }
    }

    private var articleScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !cache.isUnavailable(summary.id) {
                    NewsArticleContent(
                        title: article?.title ?? (article == nil ? summary.title : nil), text: article?.text ?? "",
                        image: imageID == cover?.id && imageID != nil ? image : (cover?.id == summary.cover?.id ? initialImage : nil),
                        coverRatio: cover.map { Double($0.width) / Double($0.height) }, edgeToEdgeCover: true
                    )
                }
                if let error = error ?? (cache.isUnavailable(summary.id) ? "Новость больше недоступна." : nil) {
                    VStack(spacing: 10) {
                        Text(error)
                            .multilineTextAlignment(.center)
                        Button("Повторить") {
                            AppHaptics.trigger()
                            Task { await load() }
                        }
                        .buttonStyle(.bordered)
                        .disabled(isLoading)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal)
                } else if article == nil {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Загрузка новости")
                } else if coverError {
                    if let cover {
                        Button("Повторить загрузку фото") {
                            AppHaptics.trigger()
                            Task { await loadCover(cover) }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(.top, cover == nil ? (close == nil ? 4 : 48) : 0)
        }
    }

    private var cover: NewsCover? {
        guard !cache.isUnavailable(summary.id) else { return nil }
        return article == nil ? summary.cover : article?.cover
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let item = try await api.article(summary.id)
            if item.cover?.id != summary.cover?.id { onStale() }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            if cache.isUnavailable(summary.id) { onStale() }
            self.error = error.localizedDescription
        }
    }

    private func loadCover(_ cover: NewsCover) async {
        guard imageID != cover.id else { return }
        coverError = false
        do {
            let data = try await covers.data(for: cover, articleID: summary.id, api: api)
            let decoded = try await NewsCoverDecoding.thumbnail(data, maxPixels: 1800)
            guard !Task.isCancelled, self.cover?.id == cover.id else { return }
            image = decoded
            imageID = cover.id
        } catch {
            guard !Task.isCancelled, self.cover?.id == cover.id else { return }
            if (error as? NewsAPIError)?.isMissing == true {
                await load()
            }
            coverError = self.cover?.id == cover.id
        }
    }
}
