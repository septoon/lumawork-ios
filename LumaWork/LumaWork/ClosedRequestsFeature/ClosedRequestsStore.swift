import Foundation
import Observation
import OSLog
#if canImport(UIKit)
import UIKit
#endif

@MainActor
@Observable
final class ClosedRequestsStore {
    private let merchantTINRepairStorageKey = "closed-requests-merchant-tin-repair-v2"

    @ObservationIgnored var workStatistics: WorkStatisticsSyncCoordinator?
    private(set) var isRefreshingVerifiedArchive = false
    private(set) var exportLease = SimpleOneAccessLease()
    private var storedSnapshot: ClosedRequestsSnapshot?
    private var archiveAccess: SimpleOneAccessSnapshot?
    private var archiveOwner: SimpleOneArchiveOwner?
    @ObservationIgnored private var snapshotLoad: Task<Void, Never>?
    private(set) var archiveSessionRevision: UInt64 = 0

    var hasArchiveAccess: Bool {
        guard let archiveAccess, archiveOwner != nil else { return false }
        return (try? SimpleOneProtectedAccess.capture()) == archiveAccess
    }

    private(set) var snapshot: ClosedRequestsSnapshot? {
        get { hasArchiveAccess ? storedSnapshot : nil }
        set { storedSnapshot = newValue }
    }
    var isImporting = false
    var isLoadingSnapshot = false
    var isDeleting = false
    var isSynchronizingClosedRequests = false
    private(set) var closedSyncProgressText: String?
    var errorMessage: String?
    var notice: String?
    private(set) var recordsRevision: UInt64 = 0
    @ObservationIgnored private var closedSyncGeneration: UInt64 = 0
    @ObservationIgnored private var closedSyncTask: Task<Int, Error>?
    @ObservationIgnored private var closedSyncTaskToken: UUID?
    @ObservationIgnored private var closedSyncTaskScope: ClosedRequestsSyncScope?
    @ObservationIgnored private var closedSyncAuthKey: String?
    @ObservationIgnored private var closedSyncPendingChanges: [SimpleOneClosedSyncChange] = []
    @ObservationIgnored private var closedSyncCheckpointAt: Date?

    func reconcileArchiveAccess() {
        let access = try? SimpleOneProtectedAccess.capture()
        let owner = access.flatMap { SimpleOneProtectedAccess.archiveOwner(for: $0) }
        guard archiveAccess != access || archiveOwner != owner else { return }
        cancelClosedRequestsSync()
        exportLease.revoke()
        exportLease = SimpleOneAccessLease()
        snapshotLoad?.cancel()
        archiveAccess = access
        archiveOwner = owner
        snapshot = nil
        recordsRevision &+= 1
        archiveSessionRevision &+= 1
        isImporting = false
        isDeleting = false
        errorMessage = nil
        notice = nil
        isLoadingSnapshot = owner != nil
        if let owner {
            let revision = archiveSessionRevision
            snapshotLoad = Task { await loadSnapshot(owner: owner, revision: revision) }
        }
    }

    func validateArchiveSession(_ revision: UInt64) throws {
        guard revision == archiveSessionRevision, hasArchiveAccess else { throw SimpleOneAccessDenied() }
        try Task.checkCancellation()
    }

    var records: [ClosedRequestRecord] {
        snapshot?.records ?? []
    }

    /// Read the archive shown by the Closed tab without constructing a store or
    /// starting a sync. Unowned legacy archives must be refreshed in the app.
    static func voiceSnapshot(for userID: String) -> (records: [ClosedRequestRecord], updatedAt: Date)? {
        guard let access = try? SimpleOneProtectedAccess.capture(),
              let owner = SimpleOneProtectedAccess.archiveOwner(for: access), owner.simpleOneUserID == userID,
              let snapshot = try? loadSnapshotFromDisk(owner: owner) else { return nil }
        let updatedAt = [snapshot.importedAt, snapshot.syncState?.lastNarrowSuccessAt, snapshot.syncState?.lastWideSuccessAt]
            .compactMap { $0 }.max() ?? snapshot.importedAt
        return (snapshot.records, updatedAt)
    }

    var needsMerchantTINRepair: Bool {
        guard let owner = archiveOwner, snapshot != nil else { return false }
        return !UserDefaults.standard.bool(forKey: merchantTINRepairStorageKey + "-" + owner.storageID)
    }

    func markMerchantTINRepairCompleted() {
        guard let owner = archiveOwner, hasArchiveAccess else { return }
        UserDefaults.standard.set(true, forKey: merchantTINRepairStorageKey + "-" + owner.storageID)
    }

    nonisolated static func deletionDateRange(in records: [ClosedRequestRecord]) -> ClosedRange<Date>? {
        let dates = records.compactMap(Self.deletionDate(for:))
        guard let earliestDate = dates.min(), let latestDate = dates.max() else {
            return nil
        }

        let calendar = Calendar.autoupdatingCurrent
        return calendar.startOfDay(for: earliestDate)...calendar.startOfDay(for: latestDate)
    }

    func recordCount(from startDate: Date, through endDate: Date) -> Int {
        let bounds = Self.inclusiveDayBounds(from: startDate, through: endDate)
        return records.lazy.filter { record in
            guard let date = Self.deletionDate(for: record) else { return false }
            return date >= bounds.start && date < bounds.endExclusive
        }.count
    }

    @discardableResult
    func deleteAllRecords() async -> Int {
        guard hasArchiveAccess, !isDeleting, !isImporting, !isLoadingSnapshot, !isSynchronizingClosedRequests else { return 0 }

        let deletedCount = records.count
        return await replaceSnapshotAfterDeletion(
            with: nil,
            deletedCount: deletedCount,
            notice: "Удалены все закрытые заявки с устройства: \(deletedCount)."
        )
    }

    @discardableResult
    func deleteRecords(from startDate: Date, through endDate: Date) async -> Int {
        guard !isDeleting, !isImporting, !isLoadingSnapshot, !isSynchronizingClosedRequests, let snapshot else { return 0 }

        let bounds = Self.inclusiveDayBounds(from: startDate, through: endDate)
        let remainingRecords = snapshot.records.filter { record in
            guard let date = Self.deletionDate(for: record) else { return true }
            return date < bounds.start || date >= bounds.endExclusive
        }
        let deletedCount = snapshot.records.count - remainingRecords.count
        guard deletedCount > 0 else {
            notice = "За выбранный период закрытые заявки не найдены."
            return 0
        }

        let updatedSnapshot: ClosedRequestsSnapshot? = remainingRecords.isEmpty
            ? nil
            : ClosedRequestsSnapshot(
                fileName: snapshot.fileName,
                importedAt: snapshot.importedAt,
                records: Self.sortRecords(remainingRecords),
                syncState: snapshot.syncState
            )
        return await replaceSnapshotAfterDeletion(
            with: updatedSnapshot,
            deletedCount: deletedCount,
            notice: "Удалено закрытых заявок: \(deletedCount)."
        )
    }

    func routeTemplateRecords(for dayKey: String, warehouseAddress: String = RouteSettings.officeAddress) async -> [ClosedRequestRecord] {
        let revision = archiveSessionRevision
        let records = records
        let result = await Task.detached(priority: .userInitiated) {
            Self.routeTemplateRecords(
                from: records,
                dayKey: dayKey,
                warehouseAddress: warehouseAddress
            )
        }.value
        return (try? validateArchiveSession(revision)) != nil ? result : []
    }

    func importSpreadsheet(from url: URL, sessionRevision: UInt64) async {
        await importSpreadsheet(sessionRevision: sessionRevision) {
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            return try XLSXRequestsParser.parse(
                data: Data(contentsOf: url),
                fileName: url.lastPathComponent.isEmpty ? "Заявки.xlsx" : url.lastPathComponent
            )
        }
    }

    private func importSpreadsheet(
        sessionRevision: UInt64,
        parse: @escaping @Sendable () throws -> ClosedRequestsSnapshot
    ) async {
        guard (try? validateArchiveSession(sessionRevision)) != nil,
              !isDeleting, !isImporting, !isLoadingSnapshot, !isSynchronizingClosedRequests else { return }
        closedSyncGeneration &+= 1
        let generation = closedSyncGeneration
        isImporting = true
        errorMessage = nil
        notice = nil
        let existingSnapshot = snapshot
        defer { if generation == closedSyncGeneration { isImporting = false } }

        do {
            let prepared = try await Task.detached(priority: .userInitiated) {
                let merged = try Self.mergeSnapshot(existing: existingSnapshot, incoming: parse())
                return (merged, try JSONEncoder().encode(merged.snapshot))
            }.value
            try validateArchiveSession(sessionRevision)
            guard generation == closedSyncGeneration else { return }
            try saveSnapshotDataToDisk(prepared.1)
            snapshot = prepared.0.snapshot
            recordsRevision &+= 1
            notice = prepared.0.notice
        } catch {
            if generation == closedSyncGeneration { errorMessage = appUserFacingErrorMessage(error) }
        }
    }

    func mergeSimpleOneClosedRequests(_ records: [SimpleOneRequestRecord]) async {
        // Closed requests are intentionally imported only from the XLSX table.
        _ = records
    }

    func beginClosedRequestsSync(
        userID: String,
        scope: ClosedRequestsSyncScope
    ) -> ClosedRequestsSyncContext? {
        guard let snapshot,
              (snapshot.syncState?.userID ?? "").isEmpty || snapshot.syncState?.userID == userID,
              !userID.isEmpty,
              !isDeleting,
              !isImporting,
              !isLoadingSnapshot,
              !isSynchronizingClosedRequests else {
            return nil
        }

        closedSyncGeneration &+= 1
        isSynchronizingClosedRequests = true
        let state = snapshot.syncState
        let storedRequestNumbers = Set(snapshot.records.map(\.requestNumber))
        let unclassifiedMissingRecords: [ClosedRequestsSyncCursor] = state?.recordsBySysID.compactMap { sysID, metadata in
            guard !storedRequestNumbers.contains(metadata.requestNumber),
                  metadata.excludedFromArchive != true else {
                return nil
            }
            return ClosedRequestsSyncCursor(updatedAt: metadata.sysUpdatedAt, sysID: sysID)
        } ?? []
        let watermark: ClosedRequestsSyncCursor?
        if scope == .wide, state?.userID == userID {
            // Historical backfill is an explicit XLSX action. Normal refreshes
            // track changes after the already reconciled recent-request head.
            watermark = state?.wideWatermark ?? state?.narrowWatermark
        } else if scope == .narrow, state?.requiresNarrowFullReconciliation == true {
            watermark = nil
        } else if let recoveryWatermark = unclassifiedMissingRecords.min() {
            watermark = recoveryWatermark
        } else if state?.userID == userID {
            watermark = scope == .narrow ? state?.narrowWatermark : state?.wideWatermark
        } else {
            watermark = nil
        }
        let knownVersionsBySysID: [String: String]
        let mayReuseVersions = state?.requiresNarrowFullReconciliation != true
            || state?.hasVerifiedReconciliationVersions == true
        if state?.userID == userID, mayReuseVersions {
            knownVersionsBySysID = state?.recordsBySysID.reduce(into: [:]) { result, entry in
                let metadata = entry.value
                if !metadata.sysUpdatedAt.isEmpty, (storedRequestNumbers.contains(metadata.requestNumber)
                    || metadata.excludedFromArchive == true) {
                    result[entry.key] = metadata.sysUpdatedAt
                }
            } ?? [:]
        } else {
            knownVersionsBySysID = [:]
        }
        return ClosedRequestsSyncContext(
            generation: closedSyncGeneration,
            watermark: watermark,
            knownVersionsBySysID: knownVersionsBySysID
        )
    }

    func finishClosedRequestsSync(generation: UInt64) {
        guard generation == closedSyncGeneration else { return }
        isSynchronizingClosedRequests = false
    }

    func cancelClosedRequestsSync() {
        closedSyncGeneration &+= 1
        closedSyncTask?.cancel()
        closedSyncTask = nil
        closedSyncTaskToken = nil
        closedSyncTaskScope = nil
        closedSyncAuthKey = nil
        closedSyncPendingChanges = []
        closedSyncCheckpointAt = nil
        isSynchronizingClosedRequests = false
        closedSyncProgressText = nil
    }

    @discardableResult
    func synchronizeFromSimpleOne(
        _ simpleOneStore: SimpleOneRequestsStore,
        scope: ClosedRequestsSyncScope,
        waitsForCurrentSync: Bool = false,
        isVerifiedRefresh: Bool = false
    ) async throws -> Int {
        guard !isRefreshingVerifiedArchive || isVerifiedRefresh else { return 0 }
        guard let authKey = simpleOneStore.browserAuthKey, simpleOneStore.isAuthorized else {
            throw SimpleOneServiceError.missingCredentials
        }
        if let existing = closedSyncTask {
            if closedSyncAuthKey != authKey {
                cancelClosedRequestsSync()
                _ = try? await existing.value
            } else if waitsForCurrentSync, scope == .narrow, closedSyncTaskScope == .wide {
                // A user asking for fresh requests takes priority over historical repair.
                cancelClosedRequestsSync()
                _ = try? await existing.value
            } else if scope == closedSyncTaskScope || closedSyncTaskScope == .wide {
                return try await existing.value
            } else {
                guard waitsForCurrentSync else { return 0 }
                _ = try await existing.value
                return try await synchronizeFromSimpleOne(simpleOneStore, scope: scope, waitsForCurrentSync: true, isVerifiedRefresh: isVerifiedRefresh)
            }
        }
        if waitsForCurrentSync { try await waitForClosedRequestsSyncAvailability() }
        try Task.checkCancellation()
        let userID = try await simpleOneStore.closedSyncUserID()
        // Another caller can have started a task while user lookup was suspended.
        if closedSyncTask != nil {
            return try await synchronizeFromSimpleOne(simpleOneStore, scope: scope, waitsForCurrentSync: waitsForCurrentSync, isVerifiedRefresh: isVerifiedRefresh)
        }
        guard simpleOneStore.isAuthorized, simpleOneStore.browserAuthKey == authKey else { throw CancellationError() }
        guard !isRefreshingVerifiedArchive || isVerifiedRefresh else { return 0 }
        guard let context = beginClosedRequestsSync(userID: userID, scope: scope) else {
            if waitsForCurrentSync { throw SimpleOneServiceError.server("Не удалось начать обновление закрытых заявок. Повторите попытку.") }
            return 0
        }

        let token = UUID()
        closedSyncTaskToken = token
        closedSyncTaskScope = scope
        closedSyncAuthKey = authKey
        closedSyncPendingChanges = []
        closedSyncCheckpointAt = nil
        closedSyncProgressText = scope == .narrow ? "Проверяю последние закрытые заявки…" : "Проверяю историю закрытых заявок…"
        let startedAt = Date()
        let logger = Logger(subsystem: "LumaWork", category: "ClosedRequestsSync")
        logger.info("Started scope=\(scope.rawValue, privacy: .public), hasWatermark=\(context.watermark != nil), knownVersions=\(context.knownVersionsBySysID.count)")
        let task = Task { @MainActor [weak self] () throws -> Int in
            guard let self else { throw CancellationError() }
#if canImport(UIKit)
            let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ClosedRequestsSync") { [weak self] in
                Task { @MainActor in
                    if self?.closedSyncTaskToken == token { self?.cancelClosedRequestsSync() }
                }
            }
            defer {
                if backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(backgroundTask) }
            }
#endif
            defer {
                workStatistics?.endRefresh()
                finishClosedRequestsSync(generation: context.generation)
                if closedSyncTaskToken == token {
                    closedSyncTask = nil
                    closedSyncTaskToken = nil
                    closedSyncTaskScope = nil
                    closedSyncAuthKey = nil
                    closedSyncPendingChanges = []
                    closedSyncProgressText = nil
                }
            }
            do {
                await workStatistics?.beginRefresh(sourceUserID: userID)
                try Task.checkCancellation()
                guard simpleOneStore.isAuthorized, simpleOneStore.browserAuthKey == authKey,
                      closedSyncTaskToken == token, closedSyncGeneration == context.generation else { throw CancellationError() }
                try workStatistics?.markSourcePassDirty()
                var watermark = context.watermark
                if scope == .wide, watermark == nil, snapshot?.syncState?.isWideBaselineTrusted != true {
                    let head = try await simpleOneStore.fetchClosedSyncHead(scope: .wide)
                    try Task.checkCancellation()
                    guard head.userID == userID, simpleOneStore.isAuthorized,
                          simpleOneStore.browserAuthKey == authKey, closedSyncTaskToken == token else { throw CancellationError() }
                    guard let cursor = head.cursor else {
                        // Keep checking for future historical changes even if the
                        // recent period and the first wide probe are both empty.
                        if snapshot?.syncState?.userID == userID { snapshot?.syncState?.lastWideSuccessAt = Date() }
                        await workStatistics?.commitBatch(SimpleOneClosedSyncBatch(userID: userID, scope: .wide, changes: [], watermark: nil, totalCount: 0), snapshot: snapshot)
                        logger.info("Completed scope=wide, changes=0, emptyHead=true")
                        return 0
                    }
                    watermark = cursor
                }
                let batch = try await simpleOneStore.fetchClosedSyncChanges(
                    scope: scope, since: watermark,
                    knownVersionsBySysID: context.knownVersionsBySysID,
                    onProgress: { [weak self] progress in
                        try await self?.receiveClosedSyncProgress(
                            progress, simpleOneStore: simpleOneStore, authKey: authKey,
                            userID: userID, scope: scope, generation: context.generation
                        )
                    }
                )
                try Task.checkCancellation()
                guard simpleOneStore.isAuthorized, simpleOneStore.browserAuthKey == authKey,
                      closedSyncTaskToken == token else { throw CancellationError() }
                let applied = await applyClosedRequestsSyncBatch(batch, generation: context.generation)
                guard applied else { throw SimpleOneServiceError.server(errorMessage ?? "Не удалось сохранить закрытые заявки.") }
                await workStatistics?.commitBatch(batch, snapshot: snapshot)
                logger.info("Completed scope=\(scope.rawValue, privacy: .public), changes=\(batch.changes.count), durationMs=\(Int(Date().timeIntervalSince(startedAt) * 1000))")
                return batch.changes.lazy.compactMap(\.record).count
            } catch {
                if !Task.isCancelled, simpleOneStore.isAuthorized, simpleOneStore.browserAuthKey == authKey,
                   closedSyncTaskToken == token {
                    try? await flushClosedSyncCheckpoint(userID: userID, scope: scope, generation: context.generation)
                }
                if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
                throw error
            }
        }
        closedSyncTask = task
        return try await task.value
    }

    private func receiveClosedSyncProgress(
        _ progress: SimpleOneClosedSyncProgress,
        simpleOneStore: SimpleOneRequestsStore, authKey: String,
        userID: String, scope: ClosedRequestsSyncScope, generation: UInt64
    ) async throws {
        try Task.checkCancellation()
        guard generation == closedSyncGeneration, simpleOneStore.isAuthorized,
              simpleOneStore.browserAuthKey == authKey else { throw CancellationError() }
        let title = scope == .narrow ? "Последние заявки" : "История"
        let total = progress.totalCount.map { " из \($0)" } ?? ""
        closedSyncProgressText = "\(title): проверено \(progress.scannedCount)\(total)"
        Logger(subsystem: "LumaWork", category: "ClosedRequestsSync")
            .info("Checked scope=\(scope.rawValue, privacy: .public), rows=\(progress.scannedCount), total=\(progress.totalCount ?? -1), changes=\(progress.changes.count)")
        closedSyncPendingChanges.append(contentsOf: progress.changes)
        if closedSyncCheckpointAt == nil || Date().timeIntervalSince(closedSyncCheckpointAt!) >= 3 {
            try await flushClosedSyncCheckpoint(userID: userID, scope: scope, generation: generation)
        }
    }

    private func flushClosedSyncCheckpoint(userID: String, scope: ClosedRequestsSyncScope, generation: UInt64) async throws {
        guard !closedSyncPendingChanges.isEmpty else { return }
        let batch = SimpleOneClosedSyncBatch(
            userID: userID, scope: scope, changes: closedSyncPendingChanges,
            watermark: nil, totalCount: nil, isComplete: false
        )
        guard await applyClosedRequestsSyncBatch(batch, generation: generation) else {
            throw SimpleOneServiceError.server(errorMessage ?? "Не удалось сохранить закрытые заявки.")
        }
        closedSyncPendingChanges = []
        closedSyncCheckpointAt = Date()
    }

    func waitForClosedRequestsSyncAvailability() async throws {
        let deadline = Date().addingTimeInterval(30)
        while isLoadingSnapshot || isImporting || isSynchronizingClosedRequests {
            try Task.checkCancellation()
            guard Date() < deadline else {
                throw SimpleOneServiceError.server(
                    "Предыдущее обновление закрытых заявок не завершилось. Повторите попытку."
                )
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        guard !isDeleting else {
            throw SimpleOneServiceError.server(
                "Дождитесь завершения удаления закрытых заявок."
            )
        }
    }

    @discardableResult
    func applyClosedRequestsSyncBatch(
        _ batch: SimpleOneClosedSyncBatch,
        generation: UInt64
    ) async -> Bool {
        guard generation == closedSyncGeneration,
              isSynchronizingClosedRequests,
              let existingSnapshot = snapshot else {
            return false
        }

        if batch.isComplete, batch.changes.isEmpty,
           var state = existingSnapshot.syncState, state.userID == batch.userID {
            let cursorUnchanged: Bool
            switch batch.scope {
            case .narrow:
                cursorUnchanged = !state.requiresNarrowFullReconciliation && batch.watermark == state.narrowWatermark
                if cursorUnchanged { state.lastNarrowSuccessAt = Date() }
            case .wide:
                cursorUnchanged = batch.watermark == state.wideWatermark
                    && state.wideConditionRevision == ClosedRequestsArchiveQuery.revision
                    && (state.isWideBaselineTrusted || !batch.establishesWideBaseline)
                if cursorUnchanged { state.lastWideSuccessAt = Date() }
            }
            if cursorUnchanged {
                // Only the in-memory polling cooldown changed. Do not traverse,
                // re-encode or rewrite thousands of unchanged archived rows.
                snapshot?.syncState = state
                isSynchronizingClosedRequests = false
                Logger(subsystem: "LumaWork", category: "ClosedRequestsSync")
                    .info("Unchanged scope=\(batch.scope.rawValue, privacy: .public), archiveWrite=skipped")
                return true
            }
        }

        do {
            let (application, data) = try await Task.detached(priority: .utility) {
                let application = try Self.prepareClosedRequestsSyncBatch(batch, existingSnapshot: existingSnapshot)
                return (application, try JSONEncoder().encode(application.snapshot))
            }.value
            guard generation == closedSyncGeneration else { return false }
            if let conflictRequestNumber = application.conflictRequestNumber {
                isSynchronizingClosedRequests = false
                errorMessage = "SimpleOne вернул конфликт идентификаторов для заявки \(conflictRequestNumber). Автообновление не применено."
                return false
            }
            // Validate the generation before committing; an old detached preparation
            // must never overwrite a newer import or an authorization change.
            try saveSnapshotDataToDisk(data)
            snapshot = application.snapshot
            if application.recordsChanged {
                recordsRevision &+= 1
            }
            if batch.isComplete { isSynchronizingClosedRequests = false }
            if batch.isComplete, application.recordsChanged {
                notice = "Закрытые заявки: +\(application.addedCount), обновлено \(application.updatedCount)."
            }
            return true
        } catch {
            if generation == closedSyncGeneration {
                isSynchronizingClosedRequests = false
                errorMessage = appUserFacingErrorMessage(error)
            }
            return false
        }
    }

    func refreshClosedArchiveAutomatically(_ simpleOneStore: SimpleOneRequestsStore) async throws {
        if isLoadingSnapshot { try await waitForClosedRequestsSyncAvailability() }
        guard !isRefreshingVerifiedArchive, !isSynchronizingClosedRequests,
              !isDeleting, !isImporting else { return }
        let access = try SimpleOneProtectedAccess.capture()
        let userID = try await simpleOneStore.closedSyncUserID()
        reconcileArchiveAccess()
        try await waitForClosedRequestsSyncAvailability()
        try Task.checkCancellation()
        try SimpleOneProtectedAccess.validate(access)
        workStatistics?.synchronizeAccess(sourceUserID: userID)
        if needsVerifiedClosedArchiveBaseline(userID: userID) {
            try await refreshVerifiedClosedArchive(simpleOneStore)
        } else if shouldRunWideClosedRequestsSync(userID: userID) {
            _ = try await synchronizeFromSimpleOne(simpleOneStore, scope: .wide)
        } else {
            workStatistics?.resumePending(sourceUserID: userID)
        }
    }

    private func needsVerifiedClosedArchiveBaseline(userID: String) -> Bool {
        needsMerchantTINRepair || snapshot?.syncState?.userID != userID ||
            snapshot?.syncState?.isWideBaselineTrusted != true || workStatistics?.requiresAuthoritativeBaseline == true
    }

    /// Shared by automatic refresh, Requests and Home.
    func refreshVerifiedClosedArchive(_ simpleOneStore: SimpleOneRequestsStore, forceBaseline: Bool = false) async throws {
        guard !isRefreshingVerifiedArchive else { return }
        errorMessage = nil; notice = nil
        isRefreshingVerifiedArchive = true
        defer {
            isRefreshingVerifiedArchive = false
            closedSyncProgressText = nil
            workStatistics?.endRefresh()
        }
        try await waitForClosedRequestsSyncAvailability()
        try Task.checkCancellation()
        let access = try SimpleOneProtectedAccess.capture()
        let userID = try await simpleOneStore.closedSyncUserID()
        reconcileArchiveAccess()
        try SimpleOneProtectedAccess.validate(access)
        workStatistics?.synchronizeAccess(sourceUserID: userID)
        if forceBaseline || needsVerifiedClosedArchiveBaseline(userID: userID) {
            await workStatistics?.beginRefresh(sourceUserID: userID)
            try SimpleOneProtectedAccess.validate(access)
            let narrow = try await simpleOneStore.fetchClosedSyncHead(scope: .narrow)
            let wide = try await simpleOneStore.fetchClosedSyncHead(scope: .wide)
            guard narrow.userID == userID, wide.userID == userID else { throw CancellationError() }
            try SimpleOneProtectedAccess.validate(access)
            try workStatistics?.markSourcePassDirty()
            closedSyncProgressText = "Готовлю XLSX-выгрузку SimpleOne…"
            let incoming = try await fetchClosedArchiveBaseline(simpleOneStore, access: access, wideHead: wide.cursor)
            try SimpleOneProtectedAccess.validate(access)
            try await waitForClosedRequestsSyncAvailability()
            try SimpleOneProtectedAccess.validate(access)
            let existing = snapshot
            let generation = closedSyncGeneration
            isImporting = true
            defer { if generation == closedSyncGeneration { isImporting = false } }
            let prepared = try await Task.detached(priority: .utility) {
                let merged = Self.mergeSnapshot(existing: existing, incoming: incoming)
                return (merged.snapshot, try JSONEncoder().encode(merged.snapshot))
            }.value
            try Task.checkCancellation()
            try SimpleOneProtectedAccess.validate(access)
            guard generation == closedSyncGeneration else { throw CancellationError() }
            try saveSnapshotDataToDisk(prepared.1)
            snapshot = prepared.0; recordsRevision &+= 1
            await setClosedRequestsSyncBaseline(userID: userID, narrow: narrow.cursor, wide: wide.cursor)
            try SimpleOneProtectedAccess.validate(access)
            guard errorMessage == nil else { throw SimpleOneServiceError.server(errorMessage!) }
            await workStatistics?.commitBaseline(records: prepared.0.records, narrow: narrow.cursor, wide: wide.cursor)
            markMerchantTINRepairCompleted()
        } else {
            _ = try await synchronizeFromSimpleOne(simpleOneStore, scope: .narrow, waitsForCurrentSync: true, isVerifiedRefresh: true)
            _ = try await synchronizeFromSimpleOne(simpleOneStore, scope: .wide, waitsForCurrentSync: true, isVerifiedRefresh: true)
        }
        if let notice = workStatistics?.notice { self.notice = notice }
    }

    private func fetchClosedArchiveBaseline(
        _ simpleOneStore: SimpleOneRequestsStore,
        access: SimpleOneAccessSnapshot,
        wideHead: ClosedRequestsSyncCursor?
    ) async throws -> ClosedRequestsSnapshot {
        do {
            let file = try await simpleOneStore.exportClosedRequestsXLSXForCurrentUser()
            try SimpleOneProtectedAccess.validate(access)
            let parsed = try await Task.detached(priority: .utility) {
                try XLSXRequestsParser.parse(data: file.data, fileName: file.fileName)
            }.value
            if !parsed.records.isEmpty || wideHead == nil { return parsed }
        } catch SimpleOneServiceError.unauthorized {
            throw SimpleOneServiceError.unauthorized
        } catch {
            if AppErrorPresentation.isCancellation(error) { throw CancellationError() }
            try SimpleOneProtectedAccess.validate(access)
            Logger(subsystem: "LumaWork", category: "ClosedRequestsSync")
                .error("XLSX baseline unavailable: category=\(NetworkDiagnostics.errorCategory(error), privacy: .public)")
        }

        try Task.checkCancellation()
        try SimpleOneProtectedAccess.validate(access)
        closedSyncProgressText = "Загружаю список закрытых заявок из SimpleOne…"
        let batch = try await simpleOneStore.fetchClosedSyncChanges(scope: .wide, since: nil, knownVersionsBySysID: [:])
        try SimpleOneProtectedAccess.validate(access)
        return ClosedRequestsSnapshot(fileName: "SimpleOne", importedAt: Date(), records: batch.changes.compactMap(\.record))
    }

    func setClosedRequestsSyncBaseline(
        userID: String,
        narrow: ClosedRequestsSyncCursor?,
        wide: ClosedRequestsSyncCursor?
    ) async {
        guard !userID.isEmpty, var snapshot else { return }
        let now = Date()
        snapshot.syncState = ClosedRequestsSyncState(
            userID: userID,
            narrowWatermark: narrow,
            wideWatermark: wide,
            wideConditionRevision: ClosedRequestsArchiveQuery.revision,
            lastNarrowSuccessAt: now,
            lastWideSuccessAt: now,
            isWideBaselineTrusted: true,
            requiresNarrowFullReconciliation: false,
            recordsBySysID: snapshot.syncState?.userID == userID
                ? snapshot.syncState?.recordsBySysID ?? [:]
                : [:]
        )
        let generation = closedSyncGeneration
        do {
            let data = try await Task.detached(priority: .utility) {
                try JSONEncoder().encode(snapshot)
            }.value
            guard generation == closedSyncGeneration else { return }
            try saveSnapshotDataToDisk(data)
            self.snapshot = snapshot
        } catch {
            errorMessage = appUserFacingErrorMessage(error)
        }
    }

    func shouldRunWideClosedRequestsSync(userID: String, now: Date = Date()) -> Bool {
        guard let state = snapshot?.syncState,
              state.userID == userID else {
            return false
        }
        guard let lastSuccess = state.lastWideSuccessAt else { return true }
        return now.timeIntervalSince(lastSuccess) >= 60
    }

    private func loadSnapshot(owner: SimpleOneArchiveOwner, revision: UInt64) async {
        defer { if revision == archiveSessionRevision { isLoadingSnapshot = false } }
        do {
            let loaded = try await Task.detached(priority: .utility) { try Self.loadSnapshotFromDisk(owner: owner) }.value
            try validateArchiveSession(revision)
            snapshot = loaded
            recordsRevision &+= 1
        } catch {
            if revision == archiveSessionRevision { errorMessage = appUserFacingErrorMessage(error) }
        }
    }

    private func replaceSnapshotAfterDeletion(
        with updatedSnapshot: ClosedRequestsSnapshot?,
        deletedCount: Int,
        notice successNotice: String
    ) async -> Int {
        let revision = archiveSessionRevision
        isDeleting = true
        errorMessage = nil
        notice = nil
        defer { if revision == archiveSessionRevision { isDeleting = false } }

        do {
            let data = try await Task.detached(priority: .userInitiated) {
                try updatedSnapshot.map { try JSONEncoder().encode($0) }
            }.value
            try validateArchiveSession(revision)
            if let data {
                try saveSnapshotDataToDisk(data)
            } else if let owner = archiveOwner {
                let url = Self.snapshotFileURL(owner: owner)
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            }
            snapshot = updatedSnapshot
            recordsRevision &+= 1
            notice = successNotice
            return deletedCount
        } catch {
            if revision == archiveSessionRevision { errorMessage = appUserFacingErrorMessage(error) }
            return 0
        }
    }

    nonisolated private struct ClosedRequestsSyncApplication: Sendable {
        let snapshot: ClosedRequestsSnapshot
        let addedCount: Int
        let updatedCount: Int
        let conflictRequestNumber: String?

        var recordsChanged: Bool {
            addedCount > 0 || updatedCount > 0
        }
    }

    nonisolated private static func prepareClosedRequestsSyncBatch(
        _ batch: SimpleOneClosedSyncBatch,
        existingSnapshot: ClosedRequestsSnapshot
    ) throws -> ClosedRequestsSyncApplication {
        if let source = existingSnapshot.syncState?.userID, !source.isEmpty, source != batch.userID {
            throw CancellationError()
        }
        var recordsByNumber: [String: ClosedRequestRecord] = [:]
        for record in existingSnapshot.records {
            recordsByNumber[record.requestNumber] = record
        }
        var state = existingSnapshot.syncState?.userID == batch.userID
            ? existingSnapshot.syncState!
            : ClosedRequestsSyncState(
                userID: batch.userID,
                narrowWatermark: nil,
                wideWatermark: nil,
                wideConditionRevision: nil,
                lastNarrowSuccessAt: nil,
                lastWideSuccessAt: nil,
                isWideBaselineTrusted: false,
                requiresNarrowFullReconciliation: false,
                recordsBySysID: [:]
            )
        var addedCount = 0
        var updatedCount = 0
        let now = Date()
        // Older app versions retained server versions after manual XLSX overwrites.
        // Only checkpoints produced by this reconciliation can vouch for their data.
        if state.requiresNarrowFullReconciliation, state.hasVerifiedReconciliationVersions != true {
            for sysID in Array(state.recordsBySysID.keys) {
                state.recordsBySysID[sysID]?.sysUpdatedAt = ""
            }
        }
        state.hasVerifiedReconciliationVersions = true
        var sysIDByRequestNumber: [String: String] = [:]
        var conflictingRequestNumbers = Set<String>()
        for (sysID, metadata) in state.recordsBySysID {
            if let otherID = sysIDByRequestNumber[metadata.requestNumber], otherID != sysID {
                conflictingRequestNumbers.insert(metadata.requestNumber)
            }
            sysIDByRequestNumber[metadata.requestNumber] = sysID
        }

        for change in batch.changes {
            if let record = change.record {
                let conflictsWithSameID = state.recordsBySysID[change.sysID].map {
                    $0.requestNumber != record.requestNumber
                } ?? false
                let conflictsWithSameNumber = sysIDByRequestNumber[record.requestNumber].map { $0 != change.sysID } ?? false
                if conflictsWithSameID || conflictsWithSameNumber || conflictingRequestNumbers.contains(record.requestNumber) {
                    return ClosedRequestsSyncApplication(
                        snapshot: existingSnapshot,
                        addedCount: 0,
                        updatedCount: 0,
                        conflictRequestNumber: record.requestNumber
                    )
                }
                if let current = recordsByNumber[record.requestNumber] {
                    let mergedRecord = preservingMerchantTIN(in: record, from: current)
                    if current != mergedRecord {
                        recordsByNumber[record.requestNumber] = mergedRecord
                        updatedCount += 1
                    }
                } else {
                    recordsByNumber[record.requestNumber] = record
                    addedCount += 1
                }
            }
            state.recordsBySysID[change.sysID] = ClosedRequestsSyncRecordMetadata(
                requestNumber: change.requestNumber,
                sysUpdatedAt: change.cursor.updatedAt,
                lastSeenAt: now,
                excludedFromArchive: change.excludedFromArchive
            )
            sysIDByRequestNumber[change.requestNumber] = change.sysID
        }

        if batch.isComplete {
            switch batch.scope {
            case .narrow:
                state.narrowWatermark = batch.watermark ?? state.narrowWatermark
                state.lastNarrowSuccessAt = now
                state.requiresNarrowFullReconciliation = false
            case .wide:
                state.wideWatermark = batch.watermark ?? state.wideWatermark
                state.isWideBaselineTrusted = batch.establishesWideBaseline
                    || (state.wideConditionRevision == ClosedRequestsArchiveQuery.revision && state.isWideBaselineTrusted)
                state.wideConditionRevision = ClosedRequestsArchiveQuery.revision
                state.lastWideSuccessAt = now
            }
        }

        let updatedSnapshot = ClosedRequestsSnapshot(
            fileName: existingSnapshot.fileName,
            importedAt: existingSnapshot.importedAt,
            records: addedCount > 0 || updatedCount > 0 ? sortRecords(Array(recordsByNumber.values)) : existingSnapshot.records,
            syncState: state
        )
        return ClosedRequestsSyncApplication(
            snapshot: updatedSnapshot,
            addedCount: addedCount,
            updatedCount: updatedCount,
            conflictRequestNumber: nil
        )
    }

    nonisolated private static func mergeSnapshot(
        existing: ClosedRequestsSnapshot?,
        incoming: ClosedRequestsSnapshot
    ) -> (snapshot: ClosedRequestsSnapshot, notice: String) {
        let duplicateCount = incoming.records.count
            - Set(incoming.records.map(\.requestNumber)).count
        guard let existing else {
            var recordsByRequestNumber: [String: ClosedRequestRecord] = [:]
            for record in incoming.records {
                recordsByRequestNumber[record.requestNumber] = record
            }
            let snapshot = ClosedRequestsSnapshot(
                fileName: incoming.fileName,
                importedAt: incoming.importedAt,
                records: sortRecords(Array(recordsByRequestNumber.values)),
                syncState: manualImportSyncState(previous: nil)
            )
            let notice = "Загружено \(snapshot.records.count) заявок из \(incoming.fileName).\(duplicateImportNotice(duplicateCount)) \(closureCodeImportSummary(for: snapshot.records))"
            return (snapshot, notice)
        }

        var recordsByRequestNumber: [String: ClosedRequestRecord] = [:]
        for record in existing.records {
            recordsByRequestNumber[record.requestNumber] = record
        }
        var addedCount = 0
        var updatedCount = 0
        var overwrittenRequestNumbers = Set<String>()

        for record in incoming.records {
            if let current = recordsByRequestNumber[record.requestNumber] {
                if current != record {
                    recordsByRequestNumber[record.requestNumber] = record
                    updatedCount += 1
                    overwrittenRequestNumbers.insert(record.requestNumber)
                }
            } else {
                recordsByRequestNumber[record.requestNumber] = record
                addedCount += 1
                overwrittenRequestNumbers.insert(record.requestNumber)
            }
        }

        let resetSyncState = manualImportSyncState(previous: existing.syncState, invalidating: overwrittenRequestNumbers)

        let mergedSnapshot = ClosedRequestsSnapshot(
            fileName: incoming.fileName,
            importedAt: incoming.importedAt,
            records: sortRecords(Array(recordsByRequestNumber.values)),
            syncState: resetSyncState
        )

        let notice = "Импорт: +\(addedCount) новых, \(updatedCount) обновлено, всего \(mergedSnapshot.records.count).\(duplicateImportNotice(duplicateCount)) \(closureCodeImportSummary(for: mergedSnapshot.records))"
        return (mergedSnapshot, notice)
    }

    nonisolated private static func duplicateImportNotice(_ count: Int) -> String {
        guard count > 0 else { return "" }
        return " Дубли в файле: \(count); использована последняя строка."
    }

    nonisolated private static func manualImportSyncState(
        previous: ClosedRequestsSyncState?,
        invalidating requestNumbers: Set<String> = []
    ) -> ClosedRequestsSyncState {
        let invalidateAll = previous?.requiresNarrowFullReconciliation == true
            && previous?.hasVerifiedReconciliationVersions != true
        let versions = (previous?.recordsBySysID ?? [:]).mapValues { metadata in
            var metadata = metadata
            if invalidateAll || requestNumbers.contains(metadata.requestNumber) { metadata.sysUpdatedAt = "" }
            return metadata
        }
        return ClosedRequestsSyncState(
            userID: previous?.userID ?? "",
            narrowWatermark: nil,
            wideWatermark: nil,
            wideConditionRevision: nil,
            lastNarrowSuccessAt: nil,
            lastWideSuccessAt: nil,
            isWideBaselineTrusted: false,
            requiresNarrowFullReconciliation: true,
            hasVerifiedReconciliationVersions: true,
            recordsBySysID: versions
        )
    }

    nonisolated private static func closureCodeImportSummary(for records: [ClosedRequestRecord]) -> String {
        let withClosureCode = records.filter { !($0.closureCode ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        let completedWithVisit = records.filter { isCompletedWithVisitClosureCode($0.closureCode) }.count
        return "Код закрытия: \(withClosureCode), с выездом: \(completedWithVisit)"
    }

    nonisolated private static func isCompletedWithVisitClosureCode(_ raw: String?) -> Bool {
        let normalizedClosureCode = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "ru_RU"))
        return normalizedClosureCode.hasPrefix("решено с выездом")
    }

    nonisolated private static func sortRecords(_ records: [ClosedRequestRecord]) -> [ClosedRequestRecord] {
        records.map { ($0, parseClosedAt(sortDateText(for: $0)) ?? .distantPast) }
        .sorted { lhs, rhs in
            if lhs.1 != rhs.1 {
                return lhs.1 > rhs.1
            }
            return lhs.0.requestNumber.localizedStandardCompare(rhs.0.requestNumber) == .orderedDescending
        }.map(\.0)
    }

    nonisolated private static func sortDateText(for record: ClosedRequestRecord) -> String {
        if isReturnEquipment(record.requestType) {
            let registeredAt = record.registeredAt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !registeredAt.isEmpty, parseClosedAt(registeredAt) != nil {
                return registeredAt
            }
        }
        return record.closedAt
    }

    nonisolated private static func deletionDate(for record: ClosedRequestRecord) -> Date? {
        parseClosedAt(sortDateText(for: record))
    }

    nonisolated private static func isReturnEquipment(_ rawType: String) -> Bool {
        let type = rawType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return type == "returnequip"
            || type == "return_equip"
            || type.contains("возврат то")
            || type.contains("возврат")
    }

    nonisolated static func closedRequestRecord(from record: SimpleOneRequestRecord) -> ClosedRequestRecord {
        let infoFields = simpleOneInfoFields(from: record)
        let merchantTIN = simpleOneInfoValue(for: "ИНН ТСП", in: infoFields)
        let closureCode = simpleOneInfoValue(for: "Код закрытия", in: infoFields)
        let resolution = simpleOneInfoValue(for: "Решение", in: infoFields)
        return ClosedRequestRecord(
            requestNumber: record.number,
            shortDescription: record.shortDescription,
            status: record.state.isEmpty ? "Закрыта" : record.state,
            rawStatus: record.stateRaw,
            engineerShift: "",
            workgroup: record.assignmentGroup,
            requestType: record.requestType,
            address: record.address,
            customer: record.customer,
            contactPerson: record.contactPerson.isEmpty ? nil : record.contactPerson,
            contactPhone: record.contactPhone,
            engineerName: record.assignedUser,
            terminalModel: record.terminalModel,
            merchantTIN: merchantTIN.isEmpty ? nil : merchantTIN,
            posEquipment: nil,
            dismantledEquipmentSerialNumber: nil,
            engineerComment: record.engineerComment,
            closedAt: record.resolvedAt,
            deadline: record.deadline,
            completedAt: record.completedAt,
            closedInMulticardAt: record.closedAt,
            additionalInformation: record.additionalInformation,
            registeredAt: record.registeredAt,
            closureCode: firstNonEmptySimpleOneValue(record.closureCode, closureCode),
            resolution: firstNonEmptySimpleOneValue(record.resolution, resolution),
            terminalID: record.terminalID,
            incomingNumber: record.incomingNumber.isEmpty ? record.number : record.incomingNumber,
            infoFields: infoFields,
            rawInfo: infoFields.map { "\($0.key): \($0.value)" }.joined(separator: "\n"),
            installedFiscalStorageSerialNumber: record.installedFiscalStorageSerialNumber,
            ofdTariffActivationCode: record.ofdTariffActivationCode,
            usedSIMCard: record.usedSIMCard
        )
    }

    nonisolated private static func preservingMerchantTIN(
        in incoming: ClosedRequestRecord,
        from current: ClosedRequestRecord
    ) -> ClosedRequestRecord {
        guard ClosedRequestsMerchantTINSupport.needsRepair(incoming.merchantTIN),
              let currentTIN = current.merchantTIN,
              !ClosedRequestsMerchantTINSupport.normalizedValidTIN(currentTIN).isEmpty,
              !currentTIN.isEmpty else {
            return incoming
        }

        var merged = incoming
        merged.merchantTIN = ClosedRequestsMerchantTINSupport.normalizedValidTIN(currentTIN)
        if !merged.infoFields.contains(where: {
            normalizedSimpleOneInfoKey($0.key) == normalizedSimpleOneInfoKey("ИНН ТСП")
        }) {
            merged.infoFields.append(ClosedRequestInfoField(
                key: "ИНН ТСП",
                value: merged.merchantTIN ?? ""
            ))
        }
        return merged
    }

    nonisolated private static func simpleOneInfoFields(from record: SimpleOneRequestRecord) -> [ClosedRequestInfoField] {
        let tableInformation = record.tableFields?
            .first { normalizedSimpleOneInfoKey($0.key) == normalizedSimpleOneInfoKey("Информация") }?
            .value ?? ""
        let tableAdditionalInformation = record.tableFields?
            .first { normalizedSimpleOneInfoKey($0.key) == normalizedSimpleOneInfoKey("Доп. информация") }?
            .value ?? ""
        let tableFields = record.tableFields?
            .compactMap { field -> ClosedRequestInfoField? in
                let value = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !field.key.isEmpty, !value.isEmpty else { return nil }
                return ClosedRequestInfoField(key: field.key, value: value)
            } ?? []
        let parsedFields = parseSimpleOneInfoFields(
            [
                record.additionalInformation ?? "",
                record.description,
                tableInformation,
                tableAdditionalInformation
            ]
        )

        let explicitFields = [
            ("Источник", "SimpleOne"),
            ("SimpleOne sys_id", record.sysID),
            ("Номер заявки", record.number),
            ("Краткое описание", record.shortDescription),
            ("Рабочая группа", record.assignmentGroup),
            ("Тип заявки", record.requestType),
            ("Контактное лицо", record.contactPerson),
            ("Модель POS-терминала", record.terminalModel),
            ("Комментарий инженера", record.engineerComment),
            ("Код закрытия", record.closureCode ?? ""),
            ("Решение", record.resolution ?? ""),
            ("Доп. информация", record.additionalInformation ?? ""),
            ("Описание", record.description),
            ("Серийный номер установленного ФН", record.installedFiscalStorageSerialNumber ?? ""),
            ("Использованный код активации тарифа ОФД", record.ofdTariffActivationCode ?? ""),
            ("Использованная SIM карта", record.usedSIMCard ?? "")
        ]
        .compactMap { key, value -> ClosedRequestInfoField? in
            let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedValue.isEmpty else { return nil }
            return ClosedRequestInfoField(key: key, value: trimmedValue)
        }

        let parsedKeys = Set(parsedFields.map { normalizedSimpleOneInfoKey($0.key) })
        let tableFieldsWithoutParsedDuplicates = tableFields.filter { !parsedKeys.contains(normalizedSimpleOneInfoKey($0.key)) }
        let parsedAndTableKeys = parsedKeys.union(tableFieldsWithoutParsedDuplicates.map { normalizedSimpleOneInfoKey($0.key) })
        let explicitFieldsWithoutDuplicates = explicitFields.filter { !parsedAndTableKeys.contains(normalizedSimpleOneInfoKey($0.key)) }
        return parsedFields + tableFieldsWithoutParsedDuplicates + explicitFieldsWithoutDuplicates
    }

    nonisolated private static func simpleOneInfoValue(
        for key: String,
        in fields: [ClosedRequestInfoField]
    ) -> String {
        let normalizedKey = normalizedSimpleOneInfoKey(key)
        return fields
            .first { normalizedSimpleOneInfoKey($0.key) == normalizedKey }?
            .value
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    nonisolated private static func firstNonEmptySimpleOneValue(_ values: String?...) -> String? {
        values
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    nonisolated private static func parseSimpleOneInfoFields(_ texts: [String]) -> [ClosedRequestInfoField] {
        texts.flatMap { text in
            text
                .split(whereSeparator: \.isNewline)
                .compactMap { rawLine -> ClosedRequestInfoField? in
                    let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !line.isEmpty else { return nil }

                    guard let separator = line.firstIndex(of: ":") else {
                        return ClosedRequestInfoField(key: line, value: "")
                    }

                    let key = String(line[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !key.isEmpty else { return nil }
                    return ClosedRequestInfoField(key: key, value: value)
                }
        }
    }

    nonisolated private static func normalizedSimpleOneInfoKey(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
    }

    nonisolated private static func parseClosedAt(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let serial = Double(trimmed) {
            let excelBaseDate = Date(timeIntervalSince1970: -2209161600)
            return excelBaseDate.addingTimeInterval(serial * 86_400)
        }

        for formatter in closedAtParsingFormatters {
            if let date = formatter.date(from: trimmed) {
                return date
            }
        }

        return nil
    }

    nonisolated private static func routeTemplateRecords(
        from records: [ClosedRequestRecord],
        dayKey targetDayKey: String,
        warehouseAddress: String
    ) -> [ClosedRequestRecord] {
        let filtered = records
            .compactMap { record -> (record: ClosedRequestRecord, date: Date, normalizedAddress: String)? in
                guard let date = routeTemplateDate(for: record, targetDayKey: targetDayKey) else {
                    return nil
                }

                let normalizedAddress = routeTemplateAddress(for: record, warehouseAddress: warehouseAddress)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !normalizedAddress.isEmpty else { return nil }

                var routeRecord = record
                routeRecord.address = normalizedAddress
                return (routeRecord, date, normalizedAddress)
            }
            .sorted { lhs, rhs in
                if lhs.date != rhs.date {
                    return lhs.date < rhs.date
                }
                return lhs.record.requestNumber.localizedStandardCompare(rhs.record.requestNumber) == .orderedAscending
        }

        var deduped = [ClosedRequestRecord]()
        var previousAddressIdentity: String?

        for item in filtered {
            let addressIdentity = routeAddressIdentity(item.normalizedAddress)
            guard previousAddressIdentity != addressIdentity else { continue }
            deduped.append(item.record)
            previousAddressIdentity = addressIdentity
        }

        return removingWarehouseEdges(from: deduped, warehouseAddress: warehouseAddress)
    }

    nonisolated private static func routeTemplateAddress(for record: ClosedRequestRecord, warehouseAddress: String) -> String {
        if isReturnEquipment(record.requestType) {
            return warehouseAddress
        }

        return record.address.normalizedAddressStartingFromAlushta()
    }

    nonisolated private static func removingWarehouseEdges(
        from records: [ClosedRequestRecord],
        warehouseAddress: String
    ) -> [ClosedRequestRecord] {
        let warehouseIdentity = routeAddressIdentity(warehouseAddress.normalizedAddressStartingFromAlushta())
        guard !warehouseIdentity.isEmpty else { return records }

        var filtered = records
        while let first = filtered.first,
              routeAddressIdentity(first.address) == warehouseIdentity {
            filtered.removeFirst()
        }

        while let last = filtered.last,
              routeAddressIdentity(last.address) == warehouseIdentity {
            filtered.removeLast()
        }

        return filtered
    }

    nonisolated private static func routeAddressIdentity(_ raw: String) -> String {
        let locale = Locale(identifier: "ru_RU")
        let folded = raw
            .normalizedAddressStartingFromAlushta()
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: locale)
            .lowercased(with: locale)
            .replacingOccurrences(of: "ё", with: "е")

        return folded.unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }

    nonisolated private static func routeTemplateDate(
        for record: ClosedRequestRecord,
        targetDayKey: String
    ) -> Date? {
        let dateTexts: [String]
        if isReturnEquipment(record.requestType) {
            dateTexts = [record.registeredAt ?? "", record.closedAt]
        } else {
            dateTexts = [record.closedAt]
        }

        return dateTexts
            .compactMap(parseClosedAt)
            .first { dayKey(from: $0) == targetDayKey }
    }

    // The previous global JSON and UserDefaults value remain in place for recovery.
    // Its syncState only identifies the latest sync, so none of its rows can be attributed automatically.
    nonisolated private static func loadSnapshotFromDisk(owner: SimpleOneArchiveOwner) throws -> ClosedRequestsSnapshot? {
        let url = snapshotFileURL(owner: owner)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let snapshot = try JSONDecoder().decode(ClosedRequestsSnapshot.self, from: Data(contentsOf: url))
        if let sourceUserID = snapshot.syncState?.userID, !sourceUserID.isEmpty, sourceUserID != owner.simpleOneUserID {
            throw SimpleOneAccessDenied()
        }
        return ClosedRequestsSnapshot(
            fileName: snapshot.fileName, importedAt: snapshot.importedAt,
            records: sortRecords(snapshot.records.map(normalizedStoredRecord(_:))), syncState: snapshot.syncState
        )
    }

    private func saveSnapshotDataToDisk(_ data: Data) throws {
        try validateArchiveSession(archiveSessionRevision)
        guard let owner = archiveOwner else { throw SimpleOneAccessDenied() }
        let fileURL = Self.snapshotFileURL(owner: owner)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: [.atomic])
    }

    nonisolated private static func normalizedStoredRecord(_ record: ClosedRequestRecord) -> ClosedRequestRecord {
        let closureCode = firstNonEmptyStoredValue(
            record.closureCode,
            storedInfoValue(for: ["Код закрытия", "Код закрытия МК", "Код закрытия заявки", "Код решения", "Результат закрытия"], in: record.infoFields)
        )
        let resolution = firstNonEmptyStoredValue(
            record.resolution,
            storedInfoValue(for: ["Решение"], in: record.infoFields)
        )

        guard closureCode != record.closureCode || resolution != record.resolution else {
            return record
        }

        return ClosedRequestRecord(
            requestNumber: record.requestNumber,
            shortDescription: record.shortDescription,
            status: record.status,
            engineerShift: record.engineerShift,
            workgroup: record.workgroup,
            requestType: record.requestType,
            address: record.address,
            customer: record.customer,
            contactPerson: record.contactPerson,
            engineerName: record.engineerName,
            terminalModel: record.terminalModel,
            merchantTIN: record.merchantTIN,
            posEquipment: record.posEquipment,
            dismantledEquipmentSerialNumber: record.dismantledEquipmentSerialNumber,
            engineerComment: record.engineerComment,
            closedAt: record.closedAt,
            registeredAt: record.registeredAt,
            closureCode: closureCode,
            resolution: resolution,
            terminalID: record.terminalID,
            incomingNumber: record.incomingNumber,
            infoFields: record.infoFields,
            rawInfo: record.rawInfo,
            installedFiscalStorageSerialNumber: record.installedFiscalStorageSerialNumber,
            ofdTariffActivationCode: record.ofdTariffActivationCode,
            usedSIMCard: record.usedSIMCard
        )
    }

    nonisolated private static func firstNonEmptyStoredValue(_ values: String?...) -> String? {
        for value in values {
            let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    nonisolated private static func storedInfoValue(for keys: [String], in infoFields: [ClosedRequestInfoField]) -> String? {
        for key in keys {
            let normalizedKey = normalizedStoredInfoKey(key)
            if let value = infoFields.first(where: { normalizedStoredInfoKey($0.key) == normalizedKey })?.value {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    nonisolated private static func normalizedStoredInfoKey(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
    }

    nonisolated private static func snapshotFileURL(owner: SimpleOneArchiveOwner) -> URL {
        owner.directory.appendingPathComponent("closed.json")
    }

    nonisolated private static func inclusiveDayBounds(
        from startDate: Date,
        through endDate: Date
    ) -> (start: Date, endExclusive: Date) {
        let calendar = Calendar.autoupdatingCurrent
        let firstDate = min(startDate, endDate)
        let lastDate = max(startDate, endDate)
        let start = calendar.startOfDay(for: firstDate)
        let lastDayStart = calendar.startOfDay(for: lastDate)
        let endExclusive = calendar.date(byAdding: .day, value: 1, to: lastDayStart)
            ?? lastDayStart.addingTimeInterval(86_400)
        return (start, endExclusive)
    }

    nonisolated private static let closedAtParsingFormatters: [DateFormatter] = {
        let formats = [
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "dd.MM.yyyy HH:mm:ss",
            "dd.MM.yyyy HH:mm",
            "dd.MM.yyyy H:mm",
            "MM.dd.yyyy HH:mm:ss",
            "MM.dd.yyyy HH:mm",
            "MM.dd.yyyy H:mm",
            "yyyy-MM-dd",
            "dd.MM.yyyy",
            "MM.dd.yyyy"
        ]

        return formats.map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            return formatter
        }
    }()

    nonisolated private static let routeDayKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    nonisolated private static func dayKey(from date: Date) -> String {
        routeDayKeyFormatter.string(from: date)
    }
}
