import PhotosUI
import SwiftUI

private enum AdminNewsFilter: String, CaseIterable {
    case all, drafts, published

    var status: NewsStatus? {
        switch self {
        case .all: nil
        case .drafts: .draft
        case .published: .published
        }
    }

    var title: String {
        switch self {
        case .all: "Все"
        case .drafts: "Черновики"
        case .published: "Опубликованные"
        }
    }
}

struct AdminNewsScreen: View {
    let api: NewsAPI
    let canEdit: Bool
    let canPublish: Bool
    @State private var filter = AdminNewsFilter.all
    @State private var page = NewsPageStore<AdminNewsSummary>()
    @State private var showsNew = false

    var body: some View {
        List {
            Picker("Статус", selection: $filter) {
                ForEach(AdminNewsFilter.allCases, id: \.self) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            ForEach(page.items) { item in
                NavigationLink {
                    editor(item: item)
                } label: {
                    AdminNewsRow(item: item)
                }
            }
            NewsListStatus(
                isLoading: page.isLoading, isEmpty: page.items.isEmpty, error: page.error,
                hasMore: page.nextCursor != nil, emptyTitle: "Нет записей",
                retry: { Task { await reload() } },
                loadMore: { Task { await page.loadMore(using: loader) } }
            )
            .listRowBackground(Color.clear)
        }
        .scrollContentBackground(.hidden)
        .background(AppTheme.background)
        .navigationTitle("Новости")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if canEdit {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Создать новость", systemImage: "plus") { showsNew = true }
                }
            }
        }
        .navigationDestination(isPresented: $showsNew) { editor(item: nil) }
        .task(id: filter) { await page.reload(clear: true, using: loader) }
        .refreshable { await reload() }
    }

    private var loader: NewsPageStore<AdminNewsSummary>.Load {
        let status = filter.status
        return { try await api.adminList(status: status, cursor: $0) }
    }

    private func reload() async {
        await page.reload(using: loader)
    }

    private func editor(item: AdminNewsSummary?) -> some View {
        AdminNewsEditorScreen(api: api, summary: item, canEdit: canEdit, canPublish: canPublish) {
            await reload()
        }
    }
}

private struct AdminNewsRow: View {
    let item: AdminNewsSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(item.title ?? item.textPreview)
                .font(.body.weight(.semibold))
                .foregroundStyle(AppTheme.ink)
                .lineLimit(2)
            Text("\(item.status.title) · \((item.publishedAt ?? item.createdAt).formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(AppTheme.mutedTint)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AdminNewsEditorScreen: View {
    let api: NewsAPI
    let summary: AdminNewsSummary?
    let canEdit: Bool
    let canPublish: Bool
    let onChange: () async -> Void
    @State private var store: AdminNewsEditorStore
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var isReadingPhoto = false
    @State private var remotePhoto: UIImage?
    @State private var remotePhotoID: String?
    @State private var photoError: String?
    @State private var photoRetry = 0
    @State private var showsPreview = false
    @State private var showsConflict = false
    @State private var showsRecovery = false
    @State private var confirmsNewDraft = false
    @State private var confirmsUnpublish = false
    @State private var showsPublication = false
    @State private var textSelection: TextSelection?
    @State private var linkDraft: LinkDraft?
    @State private var linkAddress = ""
    @FocusState private var focusedField: Field?

    private enum Field { case title, text }
    private struct LinkDraft: Identifiable {
        let id = UUID()
        let source: String
        let range: Range<String.Index>
        var label: String { String(source[range]) }
    }

    init(api: NewsAPI, summary: AdminNewsSummary?, canEdit: Bool, canPublish: Bool, onChange: @escaping () async -> Void) {
        self.api = api
        self.summary = summary
        self.canEdit = canEdit
        self.canPublish = canPublish
        self.onChange = onChange
        _store = State(initialValue: AdminNewsEditorStore(api: api, id: summary?.id))
    }

    var body: some View {
        Group {
            if store.isReady {
                form
            } else if store.isLoading || store.error == nil {
                ProgressView("Загрузка новости")
            } else {
                ContentUnavailableView {
                    Label("Новость не загрузилась", systemImage: "newspaper")
                } description: {
                    Text(store.error ?? "")
                } actions: {
                    Button("Повторить") { Task { await store.load() } }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.background)
        .navigationTitle(store.item == nil && summary == nil ? "Новая новость" : store.item?.status.title ?? "Новость")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(store.isSaving)
        .task { await store.load() }
        .task(id: "\(store.item?.cover?.id ?? "")|\(photoRetry)") { await loadRemotePhoto() }
        .task(id: selectedPhoto) { await readPhoto() }
        .sheet(isPresented: $showsPreview) {
            previewSheet
        }
        .sheet(isPresented: $showsPublication) {
            if let item = store.item {
                NewsPublicationSheet(
                    store: store, item: item, image: displayedPhoto,
                    headline: cardHeadline, onChange: onChange
                )
            }
        }
        .sheet(isPresented: $showsConflict) {
            if let latest = store.latest {
                NewsConflictSheet(api: api, latest: latest) { keepingLocalChanges in
                    store.resolveConflict(keepingLocalChanges: keepingLocalChanges)
                    showsConflict = false
                    Task { await onChange() }
                }
            }
        }
        .sheet(isPresented: $showsRecovery) {
            NewsDraftRecoverySheet(api: api, store: store)
        }
        .sheet(item: $linkDraft) { draft in
            NavigationStack {
                Form {
                    Section("Выделенный текст") {
                        Text(draft.label).lineLimit(3)
                    }
                    Section("Адрес") {
                        TextField("https://", text: $linkAddress)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                .navigationTitle("Вставить ссылку")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Отмена") { linkDraft = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Вставить") {
                            guard store.text == draft.source,
                                  let markup = NewsText.linkMarkup(label: draft.label, address: linkAddress) else { return }
                            store.text.replaceSubrange(draft.range, with: markup)
                            textSelection = nil
                            linkDraft = nil
                        }
                        .disabled(store.text != draft.source || NewsText.linkMarkup(label: draft.label, address: linkAddress) == nil)
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Создать новый черновик?", isPresented: $confirmsNewDraft, titleVisibility: .visible) {
            Button("Продолжить создание") { store.allowNewDraft() }
        } message: {
            Text("Используйте это действие после проверки списка, если отправленного черновика там нет.")
        }
        .confirmationDialog("Снять новость с публикации?", isPresented: $confirmsUnpublish, titleVisibility: .visible) {
            Button("Снять с публикации", role: .destructive) {
                Task {
                    await store.unpublish()
                    if store.isDraft { await onChange() }
                }
            }
        } message: {
            Text("Запись вернётся в черновики и исчезнет из ленты.")
        }
    }

    private var form: some View {
        @Bindable var store = store
        return Form {
            if fieldsEditable {
                Section {
                    TextField("Заголовок (необязательно)", text: $store.title, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($focusedField, equals: .title)
                    TextEditor(text: $store.text, selection: $textSelection)
                        .frame(minHeight: 170)
                        .focused($focusedField, equals: .text)
                        .accessibilityLabel("Текст новости")
                    Button {
                        guard let range = selectedLinkRange else { return }
                        linkAddress = ""
                        linkDraft = LinkDraft(source: store.text, range: range)
                    } label: {
                        Label("Вставить ссылку", systemImage: "link")
                    }
                    .disabled(selectedLinkRange == nil)
                    .accessibilityHint("Выделите фрагмент текста новости")
                } header: {
                    Text("Оригинал новости")
                } footer: {
                    if let validation = store.validation, !store.text.isEmpty || store.title.unicodeScalars.count > 160 {
                        Text(validation)
                    }
                }
                .disabled(store.isSaving || store.pendingPublication != nil)
                coverSection
                    .disabled(store.isSaving || store.pendingPublication != nil)
            }
            if !cardHeadline.isEmpty {
                Section("Предпросмотр") {
                    NewsCard(
                        headline: cardHeadline, publishedAt: store.item?.publishedAt ?? .now,
                        hasCover: store.showsCover, image: displayedPhoto
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    Button("Открыть полный текст") {
                        focusedField = nil
                        showsPreview = true
                    }
                }
            }
            feedback
            actions
        }
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }

    private var selectedLinkRange: Range<String.Index>? {
        guard case .selection(let range) = textSelection?.indices,
              !range.isEmpty, range.lowerBound >= store.text.startIndex,
              range.upperBound <= store.text.endIndex,
              !store.text[range].contains(where: \.isNewline),
              !store.text[range].allSatisfy(\.isWhitespace) else { return nil }
        return range
    }

    private var coverSection: some View {
        Section("Обложка") {
            if store.showsCover, let displayedPhoto {
                NewsCoverImage(image: displayedPhoto)
                    .clipShape(.rect(cornerRadius: 10))
            }
            if isReadingPhoto { ProgressView("Чтение фото…") }
            PhotosPicker(
                selection: $selectedPhoto, matching: .images, preferredItemEncoding: .current
            ) {
                Label(store.showsCover ? "Заменить фото" : "Выбрать фото", systemImage: "photo")
            }
            .disabled(store.isSaving || isReadingPhoto)
            if store.showsCover {
                Button("Убрать фото", role: .destructive) {
                    selectedPhoto = nil
                    photoError = nil
                    store.removeCover()
                }
                .disabled(store.isSaving || isReadingPhoto)
            }
            if let photoError {
                Text(photoError)
                    .foregroundStyle(AppTheme.dangerTint)
                if selectedPhoto == nil, store.item?.cover != nil {
                    Button("Повторить загрузку фото") { photoRetry += 1 }
                }
            }
        }
    }

    @ViewBuilder private var feedback: some View {
        if store.isSaving {
            Section {
                if let progress = store.uploadProgress {
                    ProgressView(value: progress) {
                        Text(progress < 1 ? "Загрузка фото…" : "Сохранение фото…")
                    }
                } else {
                    ProgressView("Выполняется запрос…")
                }
            }
        }
        if let error = store.error {
            Section {
                Text(error).foregroundStyle(AppTheme.dangerTint)
            }
        }
        if let notice = store.notice {
            Section {
                Text(notice).foregroundStyle(AppTheme.mutedTint)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        Section {
            if store.needsReview {
                if store.latest != nil {
                    Button("Сверить с актуальной версией") {
                        focusedField = nil
                        showsConflict = true
                    }
                } else {
                    Button("Загрузить актуальную версию") { Task { await store.fetchLatest() } }
                }
            } else if store.uncertainCreate != nil {
                Text("Запрос создания мог дойти до сервера. Проверьте список черновиков.")
                    .font(.footnote)
                Button("Проверить черновики") {
                    focusedField = nil
                    showsRecovery = true
                }
                Button("Черновика нет в списке") { confirmsNewDraft = true }
            } else if store.pendingPublication != nil {
                Button("Повторить подтверждение публикации") { showsPublication = true }
                    .disabled(store.isSaving)
            } else if store.isDraft {
                if canEdit {
                    Button("Сохранить черновик") {
                        focusedField = nil
                        Task { if await store.save() { await onChange() } }
                    }
                    .disabled(!canSubmitEdits || (store.item != nil && !store.hasChanges))
                }
                if canPublish {
                    Button("Опубликовать") {
                        focusedField = nil
                        Task {
                            if store.item == nil || store.hasChanges {
                                guard canEdit, await store.save() else { return }
                                await onChange()
                            }
                            showsPublication = true
                        }
                    }
                    .disabled(store.isSaving || isReadingPhoto || (canEdit && store.validation != nil))
                }
            } else if canPublish {
                Button("Снять с публикации", role: .destructive) { confirmsUnpublish = true }
                    .disabled(store.isSaving)
            }
        }
    }

    private var fieldsEditable: Bool {
        canEdit && store.isDraft
    }

    private var canSubmitEdits: Bool {
        !store.isSaving && !isReadingPhoto && store.validation == nil
    }

    private var cardHeadline: String {
        store.normalizedTitle
            ?? (!store.hasChanges && store.item?.revision == summary?.revision ? summary?.textPreview : nil)
            ?? NewsText.preview(store.text)
    }

    private var displayedPhoto: UIImage? {
        guard store.showsCover else { return nil }
        return store.chosenCover?.preview ?? (remotePhotoID == store.item?.cover?.id ? remotePhoto : nil)
    }

    private var previewSheet: some View {
        NavigationStack {
            ScrollView {
                NewsArticleContent(
                    title: store.normalizedTitle, text: store.text, image: displayedPhoto,
                    coverRatio: newsAspectRatio(image: displayedPhoto, cover: store.showsCover ? store.item?.cover : nil)
                )
            }
            .background(AppTheme.background)
            .navigationTitle("Предпросмотр")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { ModalCloseButton { showsPreview = false } } }
        }
        .appEditorSheetStyle()
    }

    private func readPhoto() async {
        isReadingPhoto = false
        guard let selectedPhoto else { return }
        isReadingPhoto = true
        photoError = nil
        defer { if self.selectedPhoto == selectedPhoto { isReadingPhoto = false } }
        do {
            guard let data = try await selectedPhoto.loadTransferable(type: Data.self) else {
                throw NewsPickedCover.CoverError.invalid
            }
            let photo = try await NewsPickedCover.validate(data)
            guard !Task.isCancelled, selectedPhoto == self.selectedPhoto else { return }
            store.replaceCover(photo)
            self.selectedPhoto = nil
        } catch {
            guard !Task.isCancelled, selectedPhoto == self.selectedPhoto else { return }
            photoError = error.localizedDescription
            self.selectedPhoto = nil
        }
    }

    private func loadRemotePhoto() async {
        guard let item = store.item, let cover = item.cover, remotePhotoID != cover.id else { return }
        do {
            let data = try await api.cover(cover, for: item.id, admin: true)
            let photo = try await NewsCoverDecoding.thumbnail(data, maxPixels: 1800)
            try Task.checkCancellation()
            remotePhoto = photo
            remotePhotoID = cover.id
            photoError = nil
        } catch {
            guard !Task.isCancelled else { return }
            photoError = "Не удалось загрузить обложку."
        }
    }
}

private struct NewsPublicationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: AdminNewsEditorStore
    let item: AdminNewsArticle
    let image: UIImage?
    let headline: String
    let onChange: () async -> Void
    @State private var isManual = false
    @State private var date = Date()

    var body: some View {
        NavigationStack {
            Form {
                Section("Аудитория") {
                    Text("Все пользователи с доступом к приложению")
                }
                Section("Дата и время в ленте") {
                    if let pending = store.pendingPublication {
                        if let date = pending.date {
                            Text(date.formatted(date: .long, time: .shortened))
                        } else {
                            Text("Сейчас")
                        }
                    } else {
                        Picker("Дата и время", selection: $isManual) {
                            Text("Сейчас").tag(false)
                            Text("Вручную").tag(true)
                        }
                        if isManual {
                            DatePicker("Публикация", selection: $date, displayedComponents: [.date, .hourAndMinute])
                        }
                    }
                }
                Section("Предпросмотр публикации") {
                    NewsCard(
                        headline: headline, publishedAt: store.pendingPublication?.date ?? (isManual ? date : .now),
                        hasCover: item.cover != nil, image: image
                    )
                    NewsArticleContent(
                        title: item.title, text: item.text, image: image,
                        coverRatio: newsAspectRatio(image: image, cover: item.cover)
                    )
                    .listRowInsets(EdgeInsets())
                }
                if let error = store.error {
                    Section { Text(error).foregroundStyle(AppTheme.dangerTint) }
                }
                Section {
                    Button(store.pendingPublication != nil && !store.isSaving ? "Повторить запрос" : "Подтвердить публикацию") {
                        Task {
                            await store.publish(saved: item, date: isManual ? date : nil)
                            if !store.isDraft {
                                dismiss()
                                await onChange()
                            } else if store.needsReview {
                                dismiss()
                            }
                        }
                    }
                    .disabled(store.isSaving || store.needsReview)
                    if store.isSaving { ProgressView("Публикация…") }
                }
            }
            .navigationTitle("Публикация")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    ModalCloseButton { dismiss() }.disabled(store.isSaving)
                }
            }
        }
        .interactiveDismissDisabled(store.isSaving)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.disabled)
    }
}

private struct NewsConflictSheet: View {
    let api: NewsAPI
    let latest: AdminNewsArticle
    let resolve: (Bool) -> Void
    @State private var image: UIImage?

    var body: some View {
        NavigationStack {
            Form {
                Section(latest.status.title) {
                    NewsArticleContent(
                        title: latest.title, text: latest.text, image: image,
                        coverRatio: newsAspectRatio(image: image, cover: latest.cover)
                    )
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    Button("Продолжить с моими правками") { resolve(true) }
                    Button("Использовать версию сервера", role: .destructive) { resolve(false) }
                } footer: {
                    Text("Сверьте текст, заголовок и обложку перед повторным сохранением.")
                }
            }
            .navigationTitle("Актуальная версия")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                guard let cover = latest.cover,
                      let data = try? await api.cover(cover, for: latest.id, admin: true) else { return }
                image = try? await NewsCoverDecoding.thumbnail(data, maxPixels: 950)
            }
        }
        .appEditorSheetStyle()
    }
}

private struct NewsDraftRecoverySheet: View {
    @Environment(\.dismiss) private var dismiss
    let api: NewsAPI
    let store: AdminNewsEditorStore
    @State private var page = NewsPageStore<AdminNewsSummary>()

    var body: some View {
        NavigationStack {
            List {
                ForEach(page.items) { item in
                    Button {
                        Task { if await store.useRecoveredDraft(item.id) { dismiss() } }
                    } label: {
                        AdminNewsRow(item: item)
                    }
                    .disabled(store.isSaving)
                }
                if let error = store.error { Text(error).foregroundStyle(AppTheme.dangerTint) }
                NewsListStatus(
                    isLoading: page.isLoading, isEmpty: page.items.isEmpty, error: page.error,
                    hasMore: page.nextCursor != nil, emptyTitle: "Нет черновиков",
                    retry: { Task { await page.reload(using: load) } },
                    loadMore: { Task { await page.loadMore(using: load) } }
                )
            }
            .navigationTitle("Проверка черновиков")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { ModalCloseButton { dismiss() } } }
            .task { await page.reload(using: load) }
            .refreshable { await page.reload(using: load) }
        }
        .appEditorSheetStyle()
    }

    private func load(_ cursor: String?) async throws -> NewsPage<AdminNewsSummary> {
        try await api.adminList(status: .draft, cursor: cursor)
    }
}

private func newsAspectRatio(image: UIImage?, cover: NewsCover?) -> Double? {
    if let image { return image.size.width / image.size.height }
    if let cover { return Double(cover.width) / Double(cover.height) }
    return nil
}
