import Foundation

private final class FixtureServer: @unchecked Sendable {
    let lock = NSLock()
    var paths: [String] = []
    var active = 0
    var maximumActive = 0
    var rows: [[String: Any]] = []
    var serialReadable = true
    var listVersion = false
    var failID: String?
    var versions: [String: String] = [:]
    var pageCap: Int?
    var filtersUpdates = false
    var conditions: [String] = []
    var requestedPageSizes: [Int] = []
    var fullDescription: String?
    var formDescription: String?

    func response(_ request: URLRequest) throws -> (Data, Int) {
        lock.lock()
        defer { lock.unlock() }
        active += 1
        maximumActive = max(maximumActive, active)
        let path = request.url!.path
        paths.append(path)
        var data: [String: Any]
        if path.hasSuffix("/list/itsm_request") {
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            let page = Int(query.first { $0.name == "page" }?.value ?? "1")!
            let requestedPageSize = Int(query.first { $0.name == "per_page" }?.value ?? "20")!
            let perPage = min(requestedPageSize, pageCap ?? requestedPageSize)
            let condition = query.first { $0.name == "condition" }?.value ?? ""
            conditions.append(condition)
            requestedPageSizes.append(requestedPageSize)
            var matching = rows
            if filtersUpdates, let range = condition.range(of: "sys_updated_at>="),
               condition[range.upperBound...].count >= 19 {
                let since = String(condition[range.upperBound...].prefix(19))
                matching = rows.filter { row in
                    (versions[row["sys_id"] as! String] ?? "2026-11-05 12:00:00") >= since
                }
            }
            let start = min((page - 1) * perPage, matching.count)
            data = ["list": matching[start..<min(start + perPage, matching.count)].map { row in
                var row = row
                if listVersion, query.first(where: { $0.name == "columns" })?.value?.contains("sys_updated_at") == true {
                    row["sys_updated_at"] = ["value": "2026-11-05 12:00:00"]
                }
                return row
            }, "total": matching.count]
        } else if path.contains("/record/") {
            data = rows.first { ($0["sys_id"] as? String) == request.url!.lastPathComponent }!
            if let text = formDescription ?? fullDescription { data["description"] = text }
        } else if path.contains("/description/"), let fullDescription {
            data = ["read_access": true, "value": fullDescription]
        } else if path.contains("/pb_sn_pos_install/") {
            data = ["read_access": serialReadable, "value": "00001234"]
        } else if path.contains("/sys_updated_at/") {
            if request.url!.lastPathComponent == failID { return (Data(), 503) }
            data = ["read_access": true, "value": versions[request.url!.lastPathComponent] ?? "2026-11-05 12:00:00"]
        } else {
            throw TestFailure("Unexpected HTTP path: \(path)")
        }
        return (try JSONSerialization.data(withJSONObject: ["status": "OK", "data": data]), 200)
    }

    func finished() { lock.lock(); active -= 1; lock.unlock() }
}

private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var server = FixtureServer()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let server = Self.server
        do {
            let (data, status) = try server.response(request)
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.025) { [self] in
                server.finished()
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }
        } catch { server.finished(); client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

private struct TestFailure: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure(message) }
}

private func fixture(_ id: String, omitSerial: Bool = false) -> [String: Any] {
    let keys = ["short_description", "multicard_terminal_address", "multicard_name_client", "multicard_terminal_model", "description", "multicard_id_terminal", "multicard_comment_ing", "multicard_additional_information", "assigned_user", "multicard_contact_person", "multicard_deadline", "pb_sn_pos_uninstall", "multicard_pos", "multicard_return_number_pos", "multicard_pin_pad", "multicard_return_number_pin", "multicard_closing_date", "resolved_at", "sys_created_at", "new_closure_code", "closure_notes"]
    var row = Dictionary(uniqueKeysWithValues: keys.map { ($0, "" as Any) })
    row["sys_id"] = id
    row["number"] = "REQ-\(id)"
    row["state"] = ["database_value": "closed", "value": "Закрыто"]
    row["multicard_request_type"] = "serviceStd"
    row["multicard_merchant_tin"] = "1234567890"
    row["resolved_at"] = "2026-11-05 12:00:00"
    if !omitSerial { row["pb_sn_pos_install"] = "00001234" }
    return row
}

private func service(_ server: FixtureServer) -> SimpleOneRequestsService {
    FixtureProtocol.server = server
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [FixtureProtocol.self]
    return SimpleOneRequestsService(baseURL: URL(string: "https://fixture.test/v1")!, session: URLSession(configuration: config))
}

@main
struct ClosedSyncTests {
    @MainActor static func main() async throws {
        var failures: [String] = []
        let cases: [(String, () async throws -> Void)] = [
            ("rows overlap while preserving cursor order", parallelRows),
            ("list versions avoid per-row version requests", listVersions),
            ("archive recovery checks just the head across capped pages", archiveInventory),
            ("full description resolves the TIN without a form request", fullDescriptionTIN),
            ("a fetched form supplies full text without a second download", reuseForm),
            ("archive recovery rejects a stalled list", stalledArchive),
            ("a repeated preview falls back to the complete form", repeatedPreview),
            ("TIN lookup cannot overwrite full text with a preview", preserveFullText),
            ("an unresolved preview cannot replace the archive", unresolvedPreview),
            ("missing serial is loaded from its readable cell", missingSerial),
            ("unreadable serial cannot erase an archived value", unreadableSerial),
            ("deltas reuse only present owned records", knownVersions),
            ("a failed later page leaves an importable checkpoint without advancing its cursor", checkpoints),
            ("an error after the ordered stopping boundary is ignored", speculativeFailure),
            ("unchanged history uses list pages without per-record HTTP", unchangedHistory),
            ("a cancelled screen waiter does not cancel the shared store sync", sharedTask),
            ("authorization revocation cannot publish old in-flight results", revokedAuthorization),
            ("a batch for B cannot merge into 1000 owned rows from A", differentArchiveOwner),
            ("an older XLSX import invalidates overwritten content versions", importedVersions),
            ("a server page-size cap cannot truncate history", cappedPages),
            ("a recent cursor stays usable while history awaits recovery", seededWideCursor),
            ("unchanged history is bounded on the server and reads no historical cells", serverDelta),
            ("unknown rows with the same timestamp as the cursor are retained", equalTimestampDelta),
            ("unchanged polling does not rewrite the archived rows", unchangedWrites),
            ("a delta cursor never declares an incomplete historical baseline complete", deltaBaseline),
            ("unseeded historical polling does not start an implicit backfill", unseededWide),
            ("updates to old closed requests still arrive through historical deltas", oldRequestDelta),
            ("routine refresh skips invalidated archive cursors", invalidatedArchive),
            ("a verified empty archive picks up every newly available closure", verifiedEmptyArchive),
            ("automatic store sync runs preflight before dirty and closes publication lifecycle", publishingLifecycle)
        ]
        for (name, test) in cases {
            do { try await test(); print("PASS: \(name)") }
            catch { failures.append(name); print("FAIL: \(name): \(error)") }
        }
        if let path = ProcessInfo.processInfo.environment["LUMAWORK_CLOSED_BENCH_ARCHIVE"] {
            try benchmarkArchive(path)
        }
        fflush(nil)
        if !failures.isEmpty { throw TestFailure("\(failures.count) regression(s) failed") }
    }

    static func parallelRows() async throws {
        let server = FixtureServer()
        server.rows = ["h", "g", "f", "e", "d", "c", "b", "a"].map { fixture($0) }
        let batch = try await service(server).fetchClosedSyncChanges(userID: "user", authKey: "test", scope: .narrow, since: nil, knownVersionsBySysID: [:])
        try expect(batch.changes.map(\.sysID) == ["h", "g", "f", "e", "d", "c", "b", "a"], "Lost or reordered rows")
        try expect(server.maximumActive > 1 && server.maximumActive <= 6, "Expected bounded overlapping HTTP requests, got \(server.maximumActive)")
    }

    static func listVersions() async throws {
        let server = FixtureServer(); server.rows = [fixture("one")]; server.listVersion = true
        let batch = try await service(server).fetchClosedSyncChanges(userID: "user", authKey: "test", scope: .narrow, since: nil, knownVersionsBySysID: [:])
        try expect(batch.changes.count == 1, "Lost complete list row")
        try expect(!server.paths.contains { $0.contains("list-cell-value") }, "A readable canonical list version needs no cell request")
    }

    static func archiveInventory() async throws {
        let server = FixtureServer()
        server.pageCap = 20
        server.rows = (1...100).reversed().map { fixture(String(format: "%03d", $0)) }
        let records = try await service(server).fetchClosedArchiveRecords(userID: "user", authKey: "test") { _, _ in }
        try expect(records.map(\.requestNumber) == server.rows.map { $0["number"] as! String }, "Archive order or rows lost")
        try expect(server.paths.filter { $0.contains("sys_updated_at") }.count == 2, "Read a version for every archive row")
        try expect(server.paths.count == 8, "Expected 5 list pages and head checks, got \(server.paths.count) requests")
    }

    static func fullDescriptionTIN() async throws {
        let server = FixtureServer()
        var row = fixture("one")
        row["multicard_merchant_tin"] = ""
        row["description"] = String(repeating: "a", count: 497) + "..."
        server.fullDescription = String(repeating: "a", count: 630) + "\nИНН ТСП: 1234567890"
        server.rows = [row]
        let records = try await service(server).fetchClosedArchiveRecords(userID: "user", authKey: "test") { _, _ in }
        try expect(records.first?.rawInfo == server.fullDescription && records.first?.merchantTIN == "1234567890", "Lost full description or TIN")
        try expect(!server.paths.contains { $0.contains("/record/") }, "Unnecessary full form")
    }

    static func reuseForm() async throws {
        let server = FixtureServer()
        var row = fixture("one", omitSerial: true)
        row["description"] = String(repeating: "a", count: 500)
        server.fullDescription = String(repeating: "a", count: 700)
        server.rows = [row]
        let records = try await service(server).fetchClosedArchiveRecords(userID: "user", authKey: "test") { _, _ in }
        try expect(records.first?.rawInfo == server.fullDescription, "Form text truncated")
        try expect(!server.paths.contains { $0.contains("/description/") }, "Downloaded the same text twice")
    }

    static func repeatedPreview() async throws {
        let server = FixtureServer()
        var row = fixture("one")
        let preview = String(repeating: "a", count: 497) + "..."
        row["description"] = preview
        server.rows = [row]
        server.fullDescription = preview
        server.formDescription = String(repeating: "a", count: 950)
        let records = try await service(server).fetchClosedArchiveRecords(userID: "user", authKey: "test") { _, _ in }
        try expect(records.first?.rawInfo == server.formDescription, "Stored a repeated list preview")
    }

    static func preserveFullText() async throws {
        let server = FixtureServer()
        var row = fixture("one")
        let preview = String(repeating: "a", count: 497) + "..."
        row["description"] = preview
        row["multicard_merchant_tin"] = ""
        server.rows = [row]
        server.fullDescription = String(repeating: "a", count: 900)
        server.formDescription = preview
        let records = try await service(server).fetchClosedArchiveRecords(userID: "user", authKey: "test") { _, _ in }
        try expect(records.first?.rawInfo == server.fullDescription, "TIN lookup overwrote the full description")
    }

    static func unresolvedPreview() async throws {
        let server = FixtureServer()
        var row = fixture("one")
        let preview = String(repeating: "a", count: 497) + "..."
        row["description"] = preview
        server.rows = [row]
        server.fullDescription = preview
        do {
            _ = try await service(server).fetchClosedArchiveRecords(userID: "user", authKey: "test") { _, _ in }
            throw TestFailure("A truncated archive was accepted")
        } catch SimpleOneServiceError.server(let message) {
            try expect(message.contains("Архив не изменён"), "Missing archive error")
        }
    }

    static func stalledArchive() async throws {
        let server = FixtureServer()
        server.pageCap = 1
        server.rows = [fixture("one"), fixture("one")]
        do {
            _ = try await service(server).fetchClosedArchiveRecords(userID: "user", authKey: "test") { _, _ in }
            throw TestFailure("Incomplete archive accepted")
        } catch SimpleOneServiceError.invalidResponse {}
    }

    static func missingSerial() async throws {
        let server = FixtureServer(); server.rows = [fixture("one", omitSerial: true)]
        let batch = try await service(server).fetchClosedSyncChanges(userID: "user", authKey: "test", scope: .narrow, since: nil, knownVersionsBySysID: [:])
        try expect(batch.changes.first?.record?.requestNumber == "REQ-one", "Readable serial fallback must not block importing the row")
        try expect(server.paths.contains { $0.contains("/pb_sn_pos_install/") }, "Missing form field must be read from its cell")
    }

    static func unreadableSerial() async throws {
        let server = FixtureServer(); server.rows = [fixture("one", omitSerial: true)]; server.serialReadable = false
        do {
            _ = try await service(server).fetchClosedSyncChanges(userID: "user", authKey: "test", scope: .narrow, since: nil, knownVersionsBySysID: [:])
            throw TestFailure("Unreadable serial was accepted")
        } catch is SimpleOneServiceError {}
    }

    @MainActor static func knownVersions() async throws {
        let record = XLSXRequestsParser.record(fromExportRow: ["Номер заявки": "REQ-present", "Статус": "closed"])!
        let cursor = ClosedRequestsSyncCursor(updatedAt: "2026-11-03 12:00:00", sysID: "present")
        let state = ClosedRequestsSyncState(userID: "user", narrowWatermark: cursor, wideWatermark: nil, lastNarrowSuccessAt: nil, lastWideSuccessAt: nil, isWideBaselineTrusted: false, requiresNarrowFullReconciliation: false, hasVerifiedReconciliationVersions: true, recordsBySysID: [
            "present": .init(requestNumber: "REQ-present", sysUpdatedAt: "2026-11-03 12:00:00", lastSeenAt: Date()),
            "deleted": .init(requestNumber: "REQ-deleted", sysUpdatedAt: "2026-11-03 12:00:00", lastSeenAt: Date())
        ])
        let store = SyncStoreHarness(snapshot: ClosedRequestsSnapshot(fileName: "test", importedAt: Date(), records: [record], syncState: state))
        let context = store.beginClosedRequestsSync(userID: "user", scope: .narrow)!
        try expect(context.watermark == cursor, "Delta moved the cursor to older records")
        try expect(context.knownVersionsBySysID == ["present": "2026-11-03 12:00:00"], "Only present owned records may skip unchanged details")
        let other = SyncStoreHarness(snapshot: store.snapshot!)
        try expect(other.beginClosedRequestsSync(userID: "other", scope: .narrow) == nil, "Another user's metadata was reused")
    }

    @MainActor static func checkpoints() async throws {
        let server = FixtureServer()
        server.rows = (0..<21).map { fixture(String(format: "%03d", 100 - $0)) }
        server.failID = "080"
        let oldCursor = ClosedRequestsSyncCursor(updatedAt: "2026-11-03 12:00:00", sysID: "old")
        let oldState = ClosedRequestsSyncState(userID: "user", narrowWatermark: oldCursor, wideWatermark: nil, lastNarrowSuccessAt: nil, lastWideSuccessAt: nil, isWideBaselineTrusted: false, requiresNarrowFullReconciliation: true, recordsBySysID: [:])
        let initial = ClosedRequestsSnapshot(fileName: "test", importedAt: Date(), records: [], syncState: oldState)
        let recorder = CheckpointRecorder(snapshot: initial)
        do {
            _ = try await service(server).fetchClosedSyncChanges(userID: "user", authKey: "test", scope: .narrow, since: nil, knownVersionsBySysID: [:], onProgress: { progress in
                try await recorder.receive(progress)
            })
            throw TestFailure("A failed second page must fail the full scan")
        } catch is SimpleOneServiceError {}
        let snapshot = await recorder.snapshot
        try expect(snapshot.records.count == 20, "The successful first page was lost")
        try expect(snapshot.syncState?.narrowWatermark == oldCursor, "Partial progress advanced the committed cursor")
        try expect(snapshot.syncState?.requiresNarrowFullReconciliation == true, "Incomplete reconciliation was marked complete")
        try expect(snapshot.syncState?.lastNarrowSuccessAt == nil, "Incomplete reconciliation was marked successful")
    }

    static func speculativeFailure() async throws {
        let server = FixtureServer(); server.rows = [fixture("z"), fixture("y"), fixture("x")]
        server.versions["y"] = "2026-11-02 12:00:00"; server.failID = "x"
        let boundary = ClosedRequestsSyncCursor(updatedAt: "2026-11-05 12:00:00", sysID: "z")
        let batch = try await service(server).fetchClosedSyncChanges(userID: "user", authKey: "test", scope: .narrow, since: boundary, knownVersionsBySysID: ["z": boundary.updatedAt])
        try expect(batch.changes.isEmpty && batch.watermark == boundary, "A speculative older error invalidated an already complete scan")
    }

    static func unchangedHistory() async throws {
        let server = FixtureServer(); server.listVersion = true
        let ids = (0..<120).map { String(format: "%03d", 999 - $0) }
        server.rows = ids.map { fixture($0) }
        let versions = Dictionary(uniqueKeysWithValues: ids.map { ($0, "2026-11-05 12:00:00") })
        let started = Date()
        let batch = try await service(server).fetchClosedSyncChanges(userID: "user", authKey: "test", scope: .wide, since: nil, knownVersionsBySysID: versions)
        try expect(batch.changes.isEmpty, "Unchanged history was unnecessarily hydrated")
        try expect(server.paths.count == 2, "Expected two list pages for 120 unchanged history rows, got \(server.paths.count) HTTP requests")
        print("BENCH: 120 unchanged rows, \(server.paths.count) HTTP requests, \(String(format: "%.3f", Date().timeIntervalSince(started)))s")
    }

    @MainActor static func sharedTask() async throws {
        let server = FixtureServer(); server.rows = [fixture("one")]
        let simpleOne = SyncSimpleOneHarness(service: service(server))
        let store = SyncStoreHarness(snapshot: deltaSnapshot())
        let screen = Task { try await store.synchronizeFromSimpleOne(simpleOne, scope: .narrow, waitsForCurrentSync: false) }
        try await Task.sleep(nanoseconds: 10_000_000)
        screen.cancel()
        let joined = try await store.synchronizeFromSimpleOne(simpleOne, scope: .narrow, waitsForCurrentSync: true)
        _ = try await screen.value
        try expect(joined == 1 && store.snapshot?.records.first?.requestNumber == "REQ-one", "Screen cancellation lost the shared sync result")
        try expect(server.paths.filter { $0.contains("/sys_updated_at/") }.count == 2, "Waiters duplicated the row scan")
        try expect(!store.isSynchronizingClosedRequests && store.closedSyncProgressText == nil, "Completed sync left a stale loading state")
    }

    @MainActor static func revokedAuthorization() async throws {
        let server = FixtureServer(); server.rows = [fixture("one")]
        let simpleOne = SyncSimpleOneHarness(service: service(server))
        let store = SyncStoreHarness(snapshot: deltaSnapshot())
        let task = Task { try await store.synchronizeFromSimpleOne(simpleOne, scope: .narrow, waitsForCurrentSync: false) }
        try await Task.sleep(nanoseconds: 10_000_000)
        simpleOne.browserAuthKey = nil
        store.cancelClosedRequestsSync()
        _ = try? await task.value
        try expect(store.snapshot?.records.isEmpty == true, "Revoked in-flight data reached the archive")
        try expect(!store.isSynchronizingClosedRequests, "Revocation left a stale loading state")
    }

    @MainActor static func differentArchiveOwner() async throws {
        let rows = (1...1000).map { index in
            XLSXRequestsParser.record(fromExportRow: [
                "Номер заявки": "REQ-\(index)", "Статус": "closed", "Заказчик": "A"
            ])!
        }
        let state = ClosedRequestsSyncState(userID: "A", narrowWatermark: nil, wideWatermark: nil,
            wideConditionRevision: nil, lastNarrowSuccessAt: nil, lastWideSuccessAt: nil,
            isWideBaselineTrusted: false, requiresNarrowFullReconciliation: false, recordsBySysID: [:])
        let existing = ClosedRequestsSnapshot(fileName: "A", importedAt: Date(), records: rows, syncState: state)
        let record = XLSXRequestsParser.record(fromExportRow: ["Номер заявки": "REQ-1", "Статус": "closed", "Заказчик": "B"])!
        let cursor = ClosedRequestsSyncCursor(updatedAt: "2026-11-06 00:00:00", sysID: "B-1")
        let change = SimpleOneClosedSyncChange(sysID: "B-1", requestNumber: "REQ-1", cursor: cursor, record: record, excludedFromArchive: false)
        let batch = SimpleOneClosedSyncBatch(userID: "B", scope: .wide, changes: [change], watermark: cursor, totalCount: 1)
        let merged = try? SyncStoreHarness.apply(batch, to: existing)
        try expect(merged == nil, "B's overlapping request was merged into A's archive")
        try expect(existing.records.count == 1000 && existing.records.allSatisfy { $0.customer == "A" }, "A's source changed")
    }

    @MainActor static func importedVersions() async throws {
        let record = XLSXRequestsParser.record(fromExportRow: ["Номер заявки": "REQ-present", "Статус": "closed", "Заказчик": "Current"] )!
        var older = record; older.customer = "Old XLSX"
        let state = ClosedRequestsSyncState(userID: "user", narrowWatermark: nil, wideWatermark: nil, lastNarrowSuccessAt: nil, lastWideSuccessAt: nil, isWideBaselineTrusted: true, requiresNarrowFullReconciliation: false, recordsBySysID: ["present": .init(requestNumber: "REQ-present", sysUpdatedAt: "2026-11-05 12:00:00", lastSeenAt: Date())])
        let existing = ClosedRequestsSnapshot(fileName: "test", importedAt: Date(), records: [record], syncState: state)
        let imported = SyncStoreHarness.importing(ClosedRequestsSnapshot(fileName: "old", importedAt: Date(), records: [older]), into: existing)
        try expect(imported.syncState?.recordsBySysID["present"]?.sysUpdatedAt == "", "A stale imported row retained the current server version")
        try expect(SyncStoreHarness(snapshot: imported).closedRequestsChangesScope(userID: "user", automatically: true) == nil, "An import triggered implicit reconciliation")
    }

    static func cappedPages() async throws {
        let server = FixtureServer(); server.pageCap = 20; server.listVersion = true
        server.rows = (0..<120).map { fixture(String(format: "%03d", 999 - $0)) }
        let batch = try await service(server).fetchClosedSyncChanges(userID: "user", authKey: "test", scope: .wide, since: nil, knownVersionsBySysID: [:])
        try expect(batch.changes.count == 120, "Server-capped pages lost \(120 - batch.changes.count) history rows")
    }

    @MainActor static func seededWideCursor() async throws {
        let cursor = ClosedRequestsSyncCursor(updatedAt: "2026-11-05 18:05:11", sysID: "head")
        let state = ClosedRequestsSyncState(userID: "user", narrowWatermark: cursor, wideWatermark: nil, lastNarrowSuccessAt: Date(), lastWideSuccessAt: nil, isWideBaselineTrusted: false, requiresNarrowFullReconciliation: false, recordsBySysID: [:])
        let snapshot = ClosedRequestsSnapshot(fileName: "legacy", importedAt: Date(), records: [], syncState: state)
        let store = SyncStoreHarness(snapshot: snapshot)
        try expect(store.beginClosedRequestsSync(userID: "user", scope: .wide) == nil, "A recent cursor was used for unverified history")
        try expect(store.closedRequestsChangesScope(userID: "user", automatically: true) == .narrow, "Recent deltas stopped while history was unverified")
        var checked = snapshot
        checked.syncState?.wideWatermark = cursor
        let now = Date()
        checked.syncState?.lastWideSuccessAt = now
        checked.syncState?.wideConditionRevision = ClosedRequestsArchiveQuery.revision
        checked.syncState?.isWideBaselineTrusted = true
        let verified = SyncStoreHarness(snapshot: checked)
        try expect(verified.closedRequestsChangesScope(userID: "user", automatically: true, now: now) == nil, "History ignored its polling cooldown")
        try expect(verified.closedRequestsChangesScope(userID: "user", automatically: true, now: now.addingTimeInterval(60)) == .wide, "History stopped receiving deltas")
        try expect(verified.closedRequestsChangesScope(userID: "user", automatically: false, now: now) == .narrow, "Manual refresh skipped the recent delta")
    }

    static func serverDelta() async throws {
        let server = FixtureServer(); server.filtersUpdates = true
        server.rows = (0..<1_000).map { fixture(String(format: "%04d", 9_999 - $0)) }
        let cursor = ClosedRequestsSyncCursor(updatedAt: "2026-11-06 00:00:00", sysID: "head")
        let batch = try await service(server).fetchClosedSyncChanges(userID: "user", authKey: "test", scope: .wide, since: cursor, knownVersionsBySysID: [:])
        try expect(batch.changes.isEmpty, "Old rows were treated as new")
        try expect(server.paths == ["/v1/list/itsm_request"], "Unchanged history still read \(server.paths.count) HTTP resources")
        try expect(server.conditions.first?.contains("sys_updated_at>=2026-11-06 00:00:00") == true, "Server was asked to scan the entire archive")
        try expect(!batch.establishesWideBaseline, "A bounded delta claimed to reconcile the entire archive")
    }

    static func equalTimestampDelta() async throws {
        let server = FixtureServer(); server.filtersUpdates = true
        server.rows = [fixture("z"), fixture("a")]
        let cursor = ClosedRequestsSyncCursor(updatedAt: "2026-11-05 12:00:00", sysID: "z")
        let batch = try await service(server).fetchClosedSyncChanges(userID: "user", authKey: "test", scope: .wide, since: cursor, knownVersionsBySysID: ["z": cursor.updatedAt])
        try expect(batch.changes.map(\.sysID) == ["a"], "Inclusive timestamp boundary skipped an unknown same-second request")
    }

    @MainActor static func unchangedWrites() async throws {
        let server = FixtureServer(); server.listVersion = true; server.rows = [fixture("one")]
        let cursor = ClosedRequestsSyncCursor(updatedAt: "2026-11-05 12:00:00", sysID: "one")
        let record = XLSXRequestsParser.record(fromExportRow: ["Номер заявки": "REQ-one", "Статус": "closed"])!
        let state = ClosedRequestsSyncState(userID: "user", narrowWatermark: cursor, wideWatermark: nil, lastNarrowSuccessAt: Date(), lastWideSuccessAt: nil, isWideBaselineTrusted: false, requiresNarrowFullReconciliation: false, recordsBySysID: ["one": .init(requestNumber: "REQ-one", sysUpdatedAt: cursor.updatedAt, lastSeenAt: Date())])
        let store = SyncStoreHarness(snapshot: ClosedRequestsSnapshot(fileName: "test", importedAt: Date(), records: [record], syncState: state))
        SyncStoreHarness.persistedWrites = 0
        let changes = try await store.synchronizeFromSimpleOne(SyncSimpleOneHarness(service: service(server)), scope: .narrow, waitsForCurrentSync: false)
        try expect(changes == 0 && store.recordsRevision == 0, "Unchanged archive rebuilt the visible rows")
        try expect(SyncStoreHarness.persistedWrites == 0, "An unchanged poll rewrote the entire archive")
    }

    @MainActor static func deltaBaseline() async throws {
        let cursor = ClosedRequestsSyncCursor(updatedAt: "2026-11-05 18:05:11", sysID: "head")
        let state = ClosedRequestsSyncState(userID: "user", narrowWatermark: cursor, wideWatermark: nil, lastNarrowSuccessAt: Date(), lastWideSuccessAt: nil, isWideBaselineTrusted: false, requiresNarrowFullReconciliation: false, recordsBySysID: [:])
        let initial = ClosedRequestsSnapshot(fileName: "test", importedAt: Date(), records: [], syncState: state)
        let batch = SimpleOneClosedSyncBatch(userID: "user", scope: .wide, changes: [], watermark: cursor, totalCount: 0, establishesWideBaseline: false)
        let updated = try SyncStoreHarness.apply(batch, to: initial)
        try expect(updated.syncState?.wideWatermark == cursor, "The delta cursor was not committed")
        try expect(updated.syncState?.isWideBaselineTrusted == false, "Delta tracking hid an incomplete historical baseline")
    }

    @MainActor static func unseededWide() async throws {
        let server = FixtureServer(); server.filtersUpdates = true
        server.rows = [fixture("z"), fixture("a")]
        let state = ClosedRequestsSyncState(userID: "user", narrowWatermark: nil, wideWatermark: nil, lastNarrowSuccessAt: Date(), lastWideSuccessAt: nil, isWideBaselineTrusted: false, requiresNarrowFullReconciliation: false, recordsBySysID: [:])
        let store = SyncStoreHarness(snapshot: ClosedRequestsSnapshot(fileName: "legacy", importedAt: Date(), records: [], syncState: state))
        let simpleOne = SyncSimpleOneHarness(service: service(server))
        try await store.refreshClosedRequestsChanges(simpleOne, automatically: true)
        do {
            try await store.refreshClosedRequestsChanges(simpleOne)
            throw TestFailure("Manual refresh did not ask for explicit recovery")
        } catch let error as SimpleOneServiceError {
            try expect(error.localizedDescription.contains("восстановите архив"), "Missing recovery instructions")
        }
        try expect(server.paths.isEmpty && store.snapshot?.records.isEmpty == true, "Unseeded refresh queried or changed the archive")
        try expect(!store.isSynchronizingClosedRequests, "Unseeded refresh left the loader active")
    }

    static func oldRequestDelta() async throws {
        let server = FixtureServer(); server.filtersUpdates = true
        var old = fixture("old"); old["resolved_at"] = "2025-03-01 12:00:00"
        server.rows = [old]; server.versions["old"] = "2026-11-06 00:00:00"
        let cursor = ClosedRequestsSyncCursor(updatedAt: "2026-11-05 18:05:11", sysID: "head")
        let batch = try await service(server).fetchClosedSyncChanges(userID: "user", authKey: "test", scope: .wide, since: cursor, knownVersionsBySysID: [:])
        try expect(batch.changes.first?.record?.requestNumber == "REQ-old", "Historical deltas were incorrectly limited by the request's closure date")
    }

    @MainActor static func invalidatedArchive() async throws {
        var snapshot = deltaSnapshot(verifiedHistory: true)
        snapshot.syncState?.requiresNarrowFullReconciliation = true
        snapshot.syncState?.wideConditionRevision = nil
        let store = SyncStoreHarness(snapshot: snapshot)
        try expect(store.closedRequestsChangesScope(userID: "user", automatically: true) == nil, "Invalidated archive was refreshed automatically")
        try expect(store.closedRequestsChangesScope(userID: "user", automatically: false) == nil, "Routine manual refresh bypassed invalidation")
    }

    @MainActor static func verifiedEmptyArchive() async throws {
        let server = FixtureServer()
        server.filtersUpdates = true
        var snapshot = deltaSnapshot(verifiedHistory: true)
        snapshot.syncState?.wideWatermark = nil
        snapshot.syncState?.lastWideSuccessAt = Date(timeIntervalSince1970: 1_760_000_000)
        let store = SyncStoreHarness(snapshot: snapshot)

        server.rows = [fixture("z"), fixture("a")]
        server.versions["a"] = "2026-11-04 00:00:00"
        let updated = try await store.synchronizeFromSimpleOne(SyncSimpleOneHarness(service: service(server)), scope: .wide, waitsForCurrentSync: false)
        try expect(updated == 2, "The delta after an empty baseline missed a newly available closure")
        try expect(server.conditions.contains { $0.contains("sys_updated_at>=") }, "An empty baseline triggered an unbounded delta")
    }

    @MainActor static func publishingLifecycle() async throws {
        let server = FixtureServer(); server.filtersUpdates = true
        let simpleOne = SyncSimpleOneHarness(service: service(server))
        let store = SyncStoreHarness(snapshot: deltaSnapshot(verifiedHistory: true))
        let publisher = WorkStatisticsSyncCoordinator(); store.workStatistics = publisher
        _ = try await store.synchronizeFromSimpleOne(simpleOne, scope: .wide, waitsForCurrentSync: false)
        try expect(publisher.events == ["preflight", "dirty", "commit", "end"], "Automatic loop bypassed preflight or left a source pass active: \(publisher.events)")
        publisher.events = []
        let previousRequests = server.paths.count
        simpleOne.onUserLookup = { store.setVerifiedRefreshForTest(true) }
        let raced = try await store.synchronizeFromSimpleOne(simpleOne, scope: .narrow, waitsForCurrentSync: false)
        try expect(raced == 0 && publisher.events.isEmpty && server.paths.count == previousRequests, "An automatic sync resumed into an explicit baseline after user lookup")
        store.setVerifiedRefreshForTest(false)
    }

    static func deltaSnapshot(verifiedHistory: Bool = false) -> ClosedRequestsSnapshot {
        let cursor = ClosedRequestsSyncCursor(updatedAt: "2026-11-03 12:00:00", sysID: "head")
        let state = ClosedRequestsSyncState(
            userID: "user", narrowWatermark: cursor, wideWatermark: verifiedHistory ? cursor : nil,
            wideConditionRevision: ClosedRequestsArchiveQuery.revision,
            lastNarrowSuccessAt: nil, lastWideSuccessAt: nil,
            isWideBaselineTrusted: verifiedHistory, requiresNarrowFullReconciliation: false, recordsBySysID: [:]
        )
        return ClosedRequestsSnapshot(fileName: "fixture", importedAt: Date(), records: [], syncState: state)
    }

    static func benchmarkArchive(_ path: String) throws {
        let original = try JSONDecoder().decode(ClosedRequestsSnapshot.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let metadata = original.syncState?.recordsBySysID ?? [:]
        let changes = original.records.prefix(20).map { record in
            var updated = record
            updated.engineerComment += " benchmark"
            let id = metadata.first { $0.value.requestNumber == record.requestNumber }?.key ?? "bench-\(record.requestNumber)"
            return SimpleOneClosedSyncChange(sysID: id, requestNumber: record.requestNumber, cursor: .init(updatedAt: "2026-11-06 00:00:00", sysID: id), record: updated, excludedFromArchive: false)
        }
        let batch = SimpleOneClosedSyncBatch(userID: original.syncState?.userID ?? "user", scope: .narrow, changes: changes, watermark: nil, totalCount: nil, isComplete: false)
        let started = Date()
        let merged = try SyncStoreHarness.apply(batch, to: original)
        let bytes = try JSONEncoder().encode(merged).count
        try expect(merged.records.count == original.records.count, "Checkpoint dropped real archive records")
        print("BENCH: real archive \(original.records.count) rows, 20-row merge + sort + JSON encode, \(String(format: "%.3f", Date().timeIntervalSince(started)))s, \(bytes) bytes")
    }
}

@MainActor final class SyncSimpleOneHarness {
    let service: SimpleOneRequestsService
    var browserAuthKey: String? = "test"
    var isAuthorized: Bool { browserAuthKey != nil }
    init(service: SimpleOneRequestsService) { self.service = service }
    var onUserLookup: (() -> Void)?
    func closedSyncUserID() async throws -> String { onUserLookup?(); return "user" }
    func fetchClosedSyncHead(scope: ClosedRequestsSyncScope) async throws -> (userID: String, cursor: ClosedRequestsSyncCursor?) {
        ("user", try await service.fetchClosedSyncHead(userID: "user", authKey: browserAuthKey ?? "", scope: scope))
    }
    func fetchClosedSyncChanges(scope: ClosedRequestsSyncScope, since: ClosedRequestsSyncCursor?, knownVersionsBySysID: [String: String], onProgress: @escaping @Sendable (SimpleOneClosedSyncProgress) async throws -> Void) async throws -> SimpleOneClosedSyncBatch {
        try await service.fetchClosedSyncChanges(userID: "user", authKey: browserAuthKey ?? "", scope: scope, since: since, knownVersionsBySysID: knownVersionsBySysID, onProgress: onProgress)
    }
}

private actor CheckpointRecorder {
    var snapshot: ClosedRequestsSnapshot
    init(snapshot: ClosedRequestsSnapshot) { self.snapshot = snapshot }
    func receive(_ progress: SimpleOneClosedSyncProgress) throws {
        let batch = SimpleOneClosedSyncBatch(userID: "user", scope: .narrow, changes: progress.changes, watermark: nil, totalCount: progress.totalCount, isComplete: false)
        snapshot = try SyncStoreHarness.apply(batch, to: snapshot)
    }
}
