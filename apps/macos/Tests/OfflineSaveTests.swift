import AVFoundation
import Combine
import Foundation
import SQLite3
import XCTest
#if os(macOS)
import Network
#endif
#if os(iOS)
@testable import Syncstr
#endif

@MainActor
extension XCTestCase {
    private func addTimedTeardown(_ description: String, _ cleanup: @escaping @MainActor () async throws -> Void) {
        addTeardownBlock { @MainActor in
            let finished = XCTestExpectation(description: description)
            let task = Task {
                defer { finished.fulfill() }
                try await cleanup()
            }
            guard await XCTWaiter.fulfillment(of: [finished], timeout: 15) == .completed else {
                task.cancel()
                return XCTFail("Timed out during teardown: \(description)")
            }
            try await task.value
        }
    }

    func removeStoreAfterTest(_ root: URL) {
        addTimedTeardown("remove store") {
            await CatalogStorage.shared.closeDatabase(at: root)
            if FileManager.default.fileExists(atPath: root.path) {
                try FileManager.default.removeItem(at: root)
            }
        }
    }

    func makeLibrary(makePlayer: @escaping (URL) -> AVPlayer = { SharedAudioPlayback.player($0) },
                     localStore: LocalMusicStore, hostConfiguration: URLSessionConfiguration = .ephemeral) -> Library {
        let library = Library(makePlayer: makePlayer, localStore: localStore, hostConfiguration: hostConfiguration, pathMonitor: nil)
        addTimedTeardown("stop library and drain background work") {
            await library.transfer.stopAndWait()
            library.closeLibrary()
            await library.inventoryTask?.value
            await library.transfer.playbackCache.maintenance?.value
            // The diagnostics writer shares the store directory.
            _ = await library.diagnostics.recent()
            await CatalogStorage.shared.closeDatabase(at: localStore.root)
        }
        return library
    }

    func makeTransfer(store: LocalMusicStore, hostConfiguration: URLSessionConfiguration = .ephemeral) -> LocalTransfer {
        let transfer = LocalTransfer(store: store, hostConfiguration: hostConfiguration, pathMonitor: nil)
        addTimedTeardown("stop transfer and close database") {
            await transfer.stopAndWait()
            await CatalogStorage.shared.closeDatabase(at: store.root)
        }
        return transfer
    }

    func waitFor(file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for the expected state", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

func saveHostFixture(_ entries: [LocalEntry], in store: LocalMusicStore) throws {
    let database = try store.database()
    let catalog = LocalCatalog(id: "fixture", name: "Library", entries: entries, source: .host)
    let host = try HostConnection(address: HostAddress("https://music.example.test"), library: catalog.id,
                                  name: catalog.name, hosts: [])
    try database.saveHostCatalog(CatalogUpdate(catalog: catalog, etag: "fixture"), connection: host,
                                 replacing: database.hostConnection())
}

/// Overwrites one stored host entry with a payload that cannot be decoded.
func breakStoredHostEntry(_ id: String, in store: LocalMusicStore) throws {
    var connection: OpaquePointer?
    guard sqlite3_open(store.root.appendingPathComponent("catalog.sqlite").path, &connection) == SQLITE_OK else {
        sqlite3_close(connection)
        throw LocalMusicError.invalidData
    }
    defer { sqlite3_close(connection) }
    let id = id.replacingOccurrences(of: "'", with: "''")
    guard sqlite3_exec(connection, "UPDATE host_entries SET payload = '{' WHERE id = '\(id)'", nil, nil, nil) == SQLITE_OK,
          sqlite3_changes(connection) == 1 else { throw LocalMusicError.invalidData }
}

/// Clears the key of one stored host entry, as a database written by an older build may hold.
func clearStoredHostEntryKey(_ id: String, in store: LocalMusicStore) throws {
    var connection: OpaquePointer?
    guard sqlite3_open(store.root.appendingPathComponent("catalog.sqlite").path, &connection) == SQLITE_OK else {
        sqlite3_close(connection)
        throw LocalMusicError.invalidData
    }
    defer { sqlite3_close(connection) }
    let id = id.replacingOccurrences(of: "'", with: "''")
    guard sqlite3_exec(connection, "UPDATE host_entries SET id = NULL WHERE id = '\(id)'", nil, nil, nil) == SQLITE_OK,
          sqlite3_changes(connection) == 1 else { throw LocalMusicError.invalidData }
}

/// Changes only the key of one stored host entry; its payload still names the track.
func rekeyStoredHostEntry(_ id: String, to key: String, in store: LocalMusicStore) throws {
    var connection: OpaquePointer?
    guard sqlite3_open(store.root.appendingPathComponent("catalog.sqlite").path, &connection) == SQLITE_OK else {
        sqlite3_close(connection)
        throw LocalMusicError.invalidData
    }
    defer { sqlite3_close(connection) }
    let quoted = [key, id].map { $0.replacingOccurrences(of: "'", with: "''") }
    guard sqlite3_exec(connection, "UPDATE host_entries SET id = '\(quoted[0])' WHERE id = '\(quoted[1])'", nil, nil, nil) == SQLITE_OK,
          sqlite3_changes(connection) == 1 else { throw LocalMusicError.invalidData }
}

/// Stores the catalog as a host's and shows it without contacting the host, for tests about browsing and playback state.
@MainActor
func showHostCatalog(_ catalog: LocalCatalog, in library: Library) throws {
    var catalog = catalog
    catalog.source = .host
    catalog.organize()
    let database = try library.localStore.database()
    let host = try HostConnection(address: HostAddress("https://music.example.test"), library: catalog.id,
                                  name: catalog.name, hosts: [])
    try database.saveHostCatalog(CatalogUpdate(catalog: catalog, etag: "fixture"), connection: host,
                                 replacing: database.hostConnection())
    try showStoredCatalog(in: library)
}

@MainActor
func showStoredCatalog(in library: Library) throws {
    guard let snapshot = try library.localStore.snapshot() else { throw LocalMusicError.invalidData }
    try library.transfer.onCatalog?(PreparedLocalCatalog(snapshot.catalog, store: library.localStore))
}

/// Holds an async step until the test opens it.
@MainActor
final class Latch {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

@MainActor
final class OfflineSaveTests: XCTestCase {
    private var root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testDeletingAllSavedMusicAfterCompletedSavesFreesEveryFile() async throws {
        let (store, entries) = try fixture()
        for (number, entry) in entries.enumerated() {
            try Data(repeating: UInt8(number + 1), count: 1024).write(to: store.fileURL(entry))
            try store.database().saveAudioPin(entry)
        }
        // A file placed by a save that never pinned it, and a playback cache file that must stay.
        let unpinned = store.root.appendingPathComponent(String(repeating: "e", count: 64) + ".mp3")
        try Data(repeating: 7, count: 512).write(to: unpinned)
        let transfer = try await hostTransfer(store)
        try cache(entries[0], transfer: transfer, number: 1)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [
            OfflineSaveRequest(id: "track:track-1", library: library, entries: [entries[0]],
                               completed: [entries[0].trackSaveIdentity], state: .complete),
            OfflineSaveRequest(id: "album:a", library: library, entries: [entries[1], entries[2]],
                               completed: Set(entries[1...2].map(\.trackSaveIdentity)), state: .complete)
        ]
        await transfer.refreshSavedAudio()
        XCTAssertEqual(transfer.savedAudio.bytes, 3 * 1024 + 512)

        try await transfer.removeAllSavedAudio()

        for entry in entries { XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(entry).path)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: unpinned.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: transfer.playbackCache.store.fileURL(entries[0]).path))
        XCTAssertTrue(try store.database().savedAudioPinList().isEmpty)
        XCTAssertTrue(transfer.saveRequests.isEmpty)
        let persisted = try JSONDecoder().decode([OfflineSaveRequest].self,
                                                 from: Data(contentsOf: store.root.appendingPathComponent("offline-saves.json")))
        XCTAssertTrue(persisted.isEmpty)
        XCTAssertEqual(transfer.savedAudio, SavedAudioSummary())
    }

    func testDeletingAllSavedMusicWaitsForASaveThatPinsAfterCancellation() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [OfflineSaveRequest(id: "track:track-1", library: library, entries: [entries[0]], state: .saving)]
        let latch = Latch()
        defer { latch.open() }
        // A download that has already started committing its file pins it even though the save was just cancelled,
        // as commitSavedFile does: the write runs where the cancellation does not reach.
        transfer.saveWorker = Task {
            await latch.wait()
            await Task {
                try? Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
                try? store.database().saveAudioPin(entries[0])
            }.value
        }
        let pinning = transfer.saveWorker
        var pinnedBeforeRemoval = false
        let removal = Task {
            try await transfer.removeAllSavedAudio { pinnedBeforeRemoval = (try? store.database().hasAudioPin(entries[0])) == true }
        }
        try await waitFor { transfer.saveWorker == nil }
        latch.open()
        try await removal.value
        await pinning?.value
        // The removal ran after the worker's pin, and removed it.
        XCTAssertTrue(pinnedBeforeRemoval)
        XCTAssertTrue(try store.database().savedAudioPinList().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(entries[0]).path))
    }

    func testSecondDeletionWaitsForTheFirstSoNoSaveStartsHalfway() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        let latch = Latch()
        transfer.saveWorker = Task { await latch.wait() }
        let first = Task { try await transfer.removeAllSavedAudio() }
        try await waitFor { transfer.saveWorker == nil }
        let second = Task { try await transfer.removeAllSavedAudio() }
        try await Task.sleep(for: .milliseconds(100))
        // The first removal still waits for the old worker; no new worker may start in the meantime.
        transfer.saveRequests = [OfflineSaveRequest(id: "track:track-1", library: library, entries: [entries[0]])]
        transfer.resumeSaves()
        XCTAssertNil(transfer.saveWorker)
        latch.open()
        try await first.value
        try await second.value
        XCTAssertTrue(transfer.saveRequests.isEmpty)
    }

    func testSaveAskedForDuringDeletionGoesAheadAfterIt() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        let latch = Latch()
        defer { latch.open() }
        transfer.saveWorker = Task { await latch.wait() }
        var waiting = false
        transfer.onSaveWaitingForRemoval = { waiting = true }
        let removal = Task { try await transfer.removeAllSavedAudio() }
        try await waitFor { transfer.saveWorker == nil }
        let save = Task { await transfer.requestSave([entries[0].track], scope: "track:track-1") }
        try await waitFor { waiting }
        XCTAssertTrue(transfer.saveRequests.isEmpty, "The save waits until the removal ends")
        latch.open()
        try await removal.value
        await save.value
        XCTAssertEqual(transfer.saveRequests.map(\.id), ["track:track-1"])
    }

    func testSaveAskedForDuringDeletionDoesNotBringBackTheRemovedRequest() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [OfflineSaveRequest(id: "album:a", library: library, entries: [entries[0], entries[1]], state: .waiting)]
        let latch = Latch()
        defer { latch.open() }
        transfer.saveWorker = Task { await latch.wait() }
        var waiting = false
        transfer.onSaveWaitingForRemoval = { waiting = true }
        let removal = Task { try await transfer.removeAllSavedAudio() }
        try await waitFor { transfer.saveWorker == nil }
        let save = Task { await transfer.requestSave([entries[0].track], scope: "album:a") }
        // The save reads the earlier request only after the removal, so it must be waiting before the removal ends.
        try await waitFor { waiting }
        latch.open()
        try await removal.value
        await save.value
        XCTAssertEqual(transfer.saveRequests.map { $0.entries.map(\.track.id) }, [[entries[0].track.id]])
    }

    func testSaveBeingPreparedWhenEverythingIsRemovedIsDropped() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        // Occupying the catalog queue holds the save's catalog read until the removal has started.
        let hold = DispatchSemaphore(value: 0)
        // Released on every exit, so a failure cannot leave the shared catalog queue blocked for later tests.
        defer { hold.signal() }
        let entered = DispatchSemaphore(value: 0)
        let blocker = Task.detached { try await CatalogStorage.shared.perform { entered.signal(); hold.wait() } }
        // The save starts only once the queue is held; otherwise its read can finish before the removal.
        let holding = await Task.detached { entered.wait(timeout: .now() + 15) }.value
        guard holding == .success else { return XCTFail("The catalog queue was not held") }
        let save = Task { await transfer.requestSave([entries[0].track], scope: "track:track-1") }
        try await waitFor { !transfer.preparingSaves.isEmpty }
        let removal = Task { try await transfer.removeAllSavedAudio() }
        // The queue stays held until the removal has dropped the preparation, so a later request cannot hide a missing cancel.
        try await waitFor { transfer.preparingSaves.isEmpty }
        hold.signal()
        try await blocker.value
        try await removal.value
        await save.value
        XCTAssertTrue(transfer.saveRequests.isEmpty)
    }

    func testUnreadableSavedFolderIsNotTakenForAnEmptyOne() throws {
        let (store, entries) = try fixture(host: false)
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        XCTAssertEqual(try store.audioFiles().keys.sorted(), [entries[0].sha256])
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: store.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: store.root.path) }
        // Removing everything would otherwise drop every pin while the files stay.
        XCTAssertThrowsError(try store.audioFiles())
        XCTAssertTrue(try LocalMusicStore(root: root.appendingPathComponent("missing")).audioFiles().isEmpty)
    }

    func testFileThatCannotBeDeletedKeepsItsPinAndRequestForAnotherTry() async throws {
        let (fixtureStore, entries) = try fixture()
        var store = fixtureStore
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let undeletable = store.fileURL(entries[0])
        store.removeFile = { url in
            if url.lastPathComponent == undeletable.lastPathComponent { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: url)
        }
        let transfer = try await hostTransfer(store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [OfflineSaveRequest(id: "track:track-1", library: library, entries: [entries[0]],
                                                    completed: [entries[0].trackSaveIdentity], state: .complete)]
        let pin = SavedAudioPin(track: entries[0].track.id, hash: entries[0].sha256)
        do {
            try await transfer.removeAllSavedAudio()
            XCTFail("Reported success while the file remained")
        } catch LocalMusicError.removalIncomplete {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: undeletable.path))
        transfer.store.removeFile = { try FileManager.default.removeItem(at: $0) }
        XCTAssertEqual(try store.database().savedAudioPinList(), [pin])
        XCTAssertEqual(transfer.savedAudio.pins, [pin])
        XCTAssertEqual(transfer.saveRequests.map(\.id), ["track:track-1"])
        try await transfer.removeAllSavedAudio()
        XCTAssertTrue(try store.database().savedAudioPinList().isEmpty)
        XCTAssertTrue(transfer.saveRequests.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(entries[0]).path))
    }

    func testSaveRequestKeepsSelectionOrderWithoutDuplicates() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        let tracks = [entries[1].track, entries[0].track, entries[1].track, entries[0].track]
        await transfer.requestSave(tracks, scope: "playlist")
        XCTAssertEqual(transfer.saveRequests.first?.entries.map(\.track.id), [entries[1].track.id, entries[0].track.id])
        transfer.stopSaveWorker()
    }

    func testTrackThatCannotBeSavedDoesNotEndARequestStillWaitingForAnother() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        try breakStoredHostEntry(entries[1].track.id, in: store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        // The host now has other content under the first track, so that track cannot be saved; the second
        // only waits for its unreadable row to come back.
        let changed = LocalEntry(track: entries[0].track, sha256: String(repeating: "f", count: 64))
        transfer.saveRequests = [OfflineSaveRequest(id: "album", library: library, entries: [changed, entries[1]])]
        transfer.saveRetryInterval = .seconds(60)
        transfer.resumeSaves()
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.first?.state, .waiting)
        XCTAssertEqual(transfer.saveRequests.first?.trackFailures.keys.sorted(), [entries[0].track.id])
        transfer.stopSaveWorker()
    }

    func testEachTrackThatFailsKeepsItsOwnMessage() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        try breakStoredHostEntry(entries[1].track.id, in: store)
        transfer.catalogRepairInterval = .seconds(3600)
        // The first track has other content on the host now; the second is a row the host sent unusable.
        transfer.unrepairableIDs = [entries[1].track.id]
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        let changed = LocalEntry(track: entries[0].track, sha256: String(repeating: "f", count: 64))
        transfer.saveRequests = [OfflineSaveRequest(id: "album", library: library, entries: [changed, entries[1]], manual: true)]
        transfer.saveRetryInterval = .seconds(60)
        transfer.resumeSaves()
        try await settled(transfer)
        let request = try XCTUnwrap(transfer.saveRequests.first)
        XCTAssertEqual(request.state, .failed)
        XCTAssertEqual(request.trackFailures, [
            entries[0].track.id: LocalMusicError.invalidData.localizedDescription,
            entries[1].track.id: String(localized: "This song can't be saved because its details in the host library couldn't be read.")
        ])
    }

    func testPendingSaveOfAnUnresolvedTrackKeepsTheAlbumFromLookingSaved() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        XCTAssertTrue(library.hasManagedCopy(entries[0].track))
        let catalog = try XCTUnwrap(library.localCatalog?.id)
        library.transfer.saveRequests = [OfflineSaveRequest(id: "album", library: catalog, entries: [entries[0]],
                                                            completed: [entries[0].trackSaveIdentity], unresolved: [entries[1].track])]
        let progress = library.saveProgress(for: [entries[0].track], scope: "album")
        XCTAssertEqual(progress, SaveProgress(saved: 1, total: 2, pending: true))
        XCTAssertFalse(progress.allSaved)
    }

    func testFailedRequestOffersARetryWhileItsTracksStillHaveCopies() async throws {
        let (store, entries) = try fixture()
        for (number, entry) in entries.enumerated() {
            try Data(repeating: UInt8(number + 1), count: 1024).write(to: store.fileURL(entry))
            try store.database().saveAudioPin(entry)
        }
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let catalog = try XCTUnwrap(library.localCatalog?.id)
        let tracks = entries.map(\.track)
        XCTAssertFalse(library.saveProgress(for: tracks, scope: "album").offersSave, "Everything is saved and nothing failed")
        // A later save of the album failed on a track whose copy from an earlier save is still there.
        library.transfer.saveRequests = [OfflineSaveRequest(id: "album", library: catalog, entries: entries,
                                                            completed: Set(entries.dropLast().map(\.trackSaveIdentity)), state: .failed,
                                                            trackFailures: [entries[2].track.id: "fixture"])]
        let progress = library.saveProgress(for: tracks, scope: "album")
        XCTAssertEqual(progress, SaveProgress(saved: 3, total: 3, pending: false, failed: true, failedTracks: 1))
        XCTAssertTrue(progress.offersSave)
        XCTAssertFalse(SaveProgress(saved: 1, total: 3, pending: true).offersSave, "A pending save offers cancelling instead")
        XCTAssertTrue(SaveProgress(saved: 1, total: 3, pending: false).offersSave)
    }

    func testTrackShowsItsFailureInAnotherRequestWhateverItsCopyOrOwnRequest() async throws {
        let (store, entries) = try fixture()
        for (number, entry) in entries.prefix(2).enumerated() {
            try Data(repeating: UInt8(number + 1), count: 1024).write(to: store.fileURL(entry))
            try store.database().saveAudioPin(entry)
        }
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let catalog = try XCTUnwrap(library.localCatalog?.id)
        library.transfer.saveRequests = [
            // An earlier save of the second track alone ended; the album failed on both tracks later.
            OfflineSaveRequest(id: "track:track-2", library: catalog, entries: [entries[1]],
                               completed: [entries[1].trackSaveIdentity], state: .complete),
            OfflineSaveRequest(id: "album", library: catalog, entries: entries, state: .failed,
                               trackFailures: [entries[0].track.id: "first", entries[1].track.id: "second"])
        ]
        // The first track still has its copy and has no request of its own.
        XCTAssertTrue(library.hasManagedCopy(entries[0].track))
        let first = library.saveRequest(for: [entries[0].track], scope: "track:track-1")
        XCTAssertEqual(first?.state, .failed)
        XCTAssertEqual(first?.trackFailures, [entries[0].track.id: "first"])
        XCTAssertTrue(library.saveProgress(for: [entries[0].track], scope: "track:track-1").offersSave)
        // The second track's own request ended before the album failed on it.
        let second = library.saveRequest(for: [entries[1].track], scope: "track:track-2")
        XCTAssertEqual(second?.state, .failed)
        XCTAssertEqual(second?.trackFailures, [entries[1].track.id: "second"])
        XCTAssertTrue(library.saveProgress(for: [entries[1].track], scope: "track:track-2").offersSave)
    }

    func testRetryingOneTrackTakesItsFailureOutOfTheOtherRequests() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        // Only the queue is looked at; no worker runs.
        transfer.setSavesBackgrounded(true)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        let retried = entries[1]
        let saved: Set<String> = [entries[0].trackSaveIdentity]
        transfer.saveRequests = [
            // Another track failed too, so the album stays failed.
            OfflineSaveRequest(id: "album", library: library, entries: [entries[0], retried], completed: saved, state: .failed,
                               trackFailures: [retried.track.id: "fixture", "track-gone": "gone"]),
            // The track failed while its row was unreadable, and nothing else is left.
            OfflineSaveRequest(id: "playlist:a", library: library, entries: [entries[0]], completed: saved, state: .failed,
                               unresolved: [retried.track], trackFailures: [retried.track.id: "fixture"]),
            // The track is one of the entries that were not saved.
            OfflineSaveRequest(id: "playlist:b", library: library, entries: [entries[0], retried], completed: saved, state: .failed,
                               trackFailures: [retried.track.id: "fixture"]),
            // The track was all the request had.
            OfflineSaveRequest(id: "playlist:c", library: library, entries: [retried], state: .failed,
                               trackFailures: [retried.track.id: "fixture"]),
            // A request that only waits for the track, without a failure, is not touched.
            OfflineSaveRequest(id: "playlist:d", library: library, entries: [retried])
        ]
        await transfer.requestSave([retried.track], scope: "track:track-2")
        let requests = Dictionary(uniqueKeysWithValues: transfer.saveRequests.map { ($0.id, $0) })
        XCTAssertEqual(requests["track:track-2"]?.isPending, true)
        XCTAssertEqual(requests["album"]?.trackFailures, ["track-gone": "gone"])
        XCTAssertEqual(requests["album"]?.entries.map(\.track.id), [entries[0].track.id])
        XCTAssertEqual(requests["album"]?.state, .failed)
        XCTAssertEqual(requests["playlist:a"]?.trackFailures, [:])
        XCTAssertEqual(requests["playlist:a"]?.unresolved.map(\.id), [])
        XCTAssertEqual(requests["playlist:a"]?.state, .complete)
        // The track leaves the request altogether, so the request does not save it a second time.
        XCTAssertEqual(requests["playlist:b"]?.trackFailures, [:])
        XCTAssertEqual(requests["playlist:b"]?.entries.map(\.track.id), [entries[0].track.id])
        XCTAssertEqual(requests["playlist:b"]?.state, .complete)
        XCTAssertEqual(requests["playlist:c"]?.trackFailures, [:])
        XCTAssertEqual(requests["playlist:c"]?.state, .cancelled)
        XCTAssertEqual(requests["playlist:d"]?.entries.map(\.track.id), [retried.track.id])
        XCTAssertEqual(requests["playlist:d"]?.state, .waiting)
        let queue = try JSONDecoder().decode([OfflineSaveRequest].self, from: Data(contentsOf: store.root.appendingPathComponent("offline-saves.json")))
        XCTAssertEqual(queue.map(\.trackFailures.count).reduce(0, +), 1)
    }

    func testTrackSavedByItsOwnRetryShowsNoFailureFromTheAlbumItFailedIn() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let catalog = try XCTUnwrap(library.localCatalog?.id)
        let track = entries[1].track
        // The album asked for audio the host has since replaced, so its entry for the track still names the old audio.
        let stale = LocalEntry(track: track, sha256: String(repeating: "f", count: 64))
        library.transfer.saveRequests = [OfflineSaveRequest(id: "album", library: catalog, entries: [entries[0], stale],
                                                            completed: [entries[0].trackSaveIdentity], state: .failed,
                                                            trackFailures: [track.id: "fixture"])]
        try cache(entries[1], transfer: library.transfer, number: 2)
        library.transfer.saveRetryInterval = .seconds(60)
        await library.transfer.requestSave([track], scope: "track:track-2")
        try await settled(library.transfer)
        await library.inventoryTask?.value
        XCTAssertTrue(library.hasManagedCopy(track))
        // The worker ran with both requests in the queue, and the album did not fail the track again.
        let shown = library.saveRequest(for: [track], scope: "track:track-2")
        XCTAssertEqual(shown?.state, .complete)
        XCTAssertEqual(shown?.trackFailures, [:])
        XCTAssertFalse(library.saveProgress(for: [track], scope: "track:track-2").offersSave)
        let album = try XCTUnwrap(library.transfer.saveRequests.first { $0.id == "album" })
        XCTAssertEqual(album.state, .complete)
        XCTAssertEqual(album.entries.map(\.track.id), [entries[0].track.id])
        XCTAssertTrue(library.saveProgress(for: entries.prefix(2).map(\.track), scope: "album").allSaved)
    }

    func testCancellingARetriedTrackLeavesNoRequestToSaveIt() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [OfflineSaveRequest(id: "album", library: library, entries: [entries[0], entries[1]],
                                                    completed: [entries[0].trackSaveIdentity], state: .failed,
                                                    trackFailures: [entries[1].track.id: "fixture"])]
        transfer.saveRetryInterval = .seconds(60)
        await transfer.requestSave([entries[1].track], scope: "track:track-2")
        try await settled(transfer)
        let retry = try XCTUnwrap(transfer.saveRequests.first { $0.id == "track:track-2" })
        XCTAssertEqual(retry.state, .waiting, "The host is not asked for audio yet")
        transfer.cancelSave(retry)
        try await settled(transfer)
        XCTAssertFalse(transfer.saveRequests.contains(where: \.isPending))
        // The audio becomes available, and a worker would save the track if any request still wanted it.
        try cache(entries[1], transfer: transfer, number: 2)
        transfer.resumeSaves()
        try await settled(transfer)
        XCTAssertFalse(store.hasFile(entries[1]))
        XCTAssertTrue(try store.database().savedAudioPinList().isEmpty)
    }

    func testOneTrackPlaylistDoesNotTakeAnotherRequestsFailureForItsOwn() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let catalog = try XCTUnwrap(library.localCatalog?.id)
        let track = entries[0].track
        library.transfer.saveRequests = [
            OfflineSaveRequest(id: "playlist:one", library: catalog, entries: [entries[0]],
                               completed: [entries[0].trackSaveIdentity], state: .complete),
            OfflineSaveRequest(id: "album", library: catalog, entries: Array(entries.prefix(2)), state: .failed,
                               trackFailures: [track.id: "fixture"])
        ]
        // The playlist's own save ended and its only track has a copy. Its request stays its own: what the menu
        // would cancel or show as pending is never the album's request.
        XCTAssertEqual(library.saveRequest(for: [track], scope: "playlist:one")?.id, "playlist:one")
        XCTAssertEqual(library.saveRequest(for: [track], scope: "playlist:one")?.state, .complete)
        // It counts the track as failed like any other playlist, and offers the retry.
        let progress = library.saveProgress(for: [track], scope: "playlist:one")
        XCTAssertEqual(progress, SaveProgress(saved: 1, total: 1, pending: false, failed: true, failedTracks: 1))
        XCTAssertTrue(progress.offersSave)
        // A playlist with no request of its own does not borrow the album's either.
        XCTAssertNil(library.saveRequest(for: [track], scope: "playlist:other"))
        // The track's own menu still shows the album's failure.
        XCTAssertEqual(library.saveRequest(for: [track], scope: "track:" + track.id)?.state, .failed)
    }

    /// An album failed on its second track, the track was retried from its own menu, and the retry failed too.
    private func albumWhoseRetriedTrackFailedAgain() async throws -> (Library, LocalMusicStore, [LocalEntry]) {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let catalog = try XCTUnwrap(library.localCatalog?.id)
        library.transfer.saveRequests = [OfflineSaveRequest(id: "album", library: catalog, entries: Array(entries.prefix(2)),
                                                            completed: [entries[0].trackSaveIdentity], state: .failed,
                                                            trackFailures: [entries[1].track.id: "album"])]
        library.transfer.saveRetryInterval = .seconds(60)
        library.transfer.setSavesBackgrounded(true)
        await library.transfer.requestSave([entries[1].track], scope: "track:track-2")
        // The host replaces the track's audio before the worker reaches it, so the retry fails as well.
        let replaced = LocalEntry(track: entries[1].track, sha256: String(repeating: "f", count: 64))
        try saveHostFixture([entries[0], replaced, entries[2]], in: store)
        library.transfer.setSavesBackgrounded(false)
        try await settled(library.transfer)
        return (library, store, entries)
    }

    func testAlbumCountsATrackWhoseOwnRetryFailedAgain() async throws {
        let (library, _, entries) = try await albumWhoseRetriedTrackFailedAgain()
        let track = entries[1].track
        // The track left the album's request when it was retried, so only its own request holds the failure.
        XCTAssertEqual(library.transfer.saveRequests.first { $0.id == "album" }?.trackFailures, [:])
        let own = library.saveRequest(for: [track], scope: "track:track-2")
        XCTAssertEqual(own?.state, .failed)
        XCTAssertEqual(own?.trackFailures, [track.id: LocalMusicError.invalidData.localizedDescription])
        // The album still says one of its tracks failed, and offers the retry.
        let progress = library.saveProgress(for: entries.prefix(2).map(\.track), scope: "album")
        XCTAssertEqual(progress, SaveProgress(saved: 1, total: 2, pending: false, failed: true, failedTracks: 1))
        XCTAssertTrue(progress.offersSave)
        XCTAssertFalse(progress.allSaved)
    }

    func testRetryingTheAlbumSettlesTheFailureATracksOwnRequestHeld() async throws {
        let (library, store, entries) = try await albumWhoseRetriedTrackFailedAgain()
        let tracks = entries.prefix(2).map(\.track)
        let offered = library.saveProgress(for: tracks, scope: "album")
        XCTAssertTrue(offered.failed && offered.offersSave, "The album menu offers the retry taken below")
        // The host has the track's audio again, and the retry comes from the album menu. No worker runs yet.
        try saveHostFixture(entries, in: store)
        library.transfer.setSavesBackgrounded(true)
        await library.transfer.requestSave(tracks, scope: "album")
        // While the album waits, the track's menu shows that save, not the ended request the track was taken from.
        XCTAssertEqual(library.transfer.saveRequests.first { $0.id == "track:track-2" }?.state, .cancelled)
        let waiting = library.saveRequest(for: [tracks[1]], scope: "track:track-2")
        XCTAssertEqual(waiting?.id, "album")
        XCTAssertEqual(waiting?.isPending, true)
        XCTAssertEqual(waiting?.trackCount, 2, "The menu names the cancel as the album's")
        XCTAssertTrue(library.saveProgress(for: [tracks[1]], scope: "track:track-2").pending)
        XCTAssertFalse(library.saveProgress(for: [tracks[1]], scope: "track:track-2").offersSave)
        try cache(entries[1], transfer: library.transfer, number: 2)
        library.transfer.setSavesBackgrounded(false)
        try await settled(library.transfer)
        await library.inventoryTask?.value
        XCTAssertEqual(library.transfer.saveRequests.first { $0.id == "album" }?.state, .complete)
        XCTAssertEqual(library.saveProgress(for: tracks, scope: "album"), SaveProgress(saved: 2, total: 2, pending: false))
        XCTAssertTrue(library.saveProgress(for: tracks, scope: "album").allSaved)
        // The track's earlier request gave the track up to the album, so it holds no failure to show again.
        XCTAssertEqual(library.transfer.saveRequests.first { $0.id == "track:track-2" }?.trackFailures, [:])
        let own = library.saveRequest(for: [tracks[1]], scope: "track:track-2")
        XCTAssertNotEqual(own?.state, .failed)
        XCTAssertEqual(own?.trackFailures ?? [:], [:])
        XCTAssertFalse(library.saveProgress(for: [tracks[1]], scope: "track:track-2").offersSave)
    }

    func testTrackSavedUnderOneRequestLeavesTheRequestThatFailsItInTheSamePass() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let catalog = try XCTUnwrap(library.localCatalog?.id)
        let track = entries[1].track
        // The album still waits with the audio the host has since replaced. The track was then asked for alone,
        // so the album had no failure for it to give up at that time.
        let stale = LocalEntry(track: track, sha256: String(repeating: "f", count: 64))
        library.transfer.saveRequests = [
            OfflineSaveRequest(id: "album", library: catalog, entries: [entries[0], stale]),
            OfflineSaveRequest(id: "track:track-2", library: catalog, entries: [entries[1]], manual: true)
        ]
        try cache(entries[1], transfer: library.transfer, number: 2)
        library.transfer.saveRetryInterval = .seconds(60)
        library.transfer.resumeSaves()
        try await settled(library.transfer)
        await library.inventoryTask?.value
        XCTAssertTrue(library.hasManagedCopy(track))
        // The album failed its entry in the pass that saved the track, and the saved track left it.
        let album = try XCTUnwrap(library.transfer.saveRequests.first { $0.id == "album" })
        XCTAssertEqual(album.trackFailures, [:])
        XCTAssertEqual(album.entries.map(\.track.id), [entries[0].track.id])
        XCTAssertEqual(album.state, .complete)
        let tracks = entries.prefix(2).map(\.track)
        XCTAssertEqual(library.saveProgress(for: tracks, scope: "album"), SaveProgress(saved: 2, total: 2, pending: false))
        XCTAssertFalse(library.saveProgress(for: [track], scope: "track:track-2").offersSave)
        let queue = try JSONDecoder().decode([OfflineSaveRequest].self, from: Data(contentsOf: store.root.appendingPathComponent("offline-saves.json")))
        XCTAssertEqual(queue.map(\.trackFailures), [[:], [:]])
    }

    func testFailureHeldByAnotherRequestDoesNotBringBackAnEndedRequestsTrackCount() async throws {
        let (store, entries) = try fixture()
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let catalog = try XCTUnwrap(library.localCatalog?.id)
        // The playlist was saved when it had three tracks and shows one now; that track's own save failed since.
        library.transfer.saveRequests = [
            OfflineSaveRequest(id: "playlist:p", library: catalog, entries: entries,
                               completed: Set(entries.map(\.trackSaveIdentity)), state: .complete),
            OfflineSaveRequest(id: "track:track-2", library: catalog, entries: [entries[1]], state: .failed,
                               trackFailures: [entries[1].track.id: "fixture"])
        ]
        XCTAssertEqual(library.saveProgress(for: [entries[1].track], scope: "playlist:p"),
                       SaveProgress(saved: 0, total: 1, pending: false, failed: true, failedTracks: 1))
    }

    func testTrackThatFailedInTwoRequestsIsCountedOnce() async throws {
        let (store, entries) = try fixture()
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let catalog = try XCTUnwrap(library.localCatalog?.id)
        let failed = entries[1].track.id
        library.transfer.saveRequests = [
            OfflineSaveRequest(id: "album", library: catalog, entries: Array(entries.prefix(2)), state: .failed,
                               trackFailures: [failed: "album", "track-gone": "gone"]),
            OfflineSaveRequest(id: "track:track-2", library: catalog, entries: [entries[1]], state: .failed,
                               trackFailures: [failed: "track"]),
            // A cancelled request's failure is nobody's any more.
            OfflineSaveRequest(id: "playlist:old", library: catalog, entries: [entries[2]], state: .cancelled,
                               trackFailures: [entries[2].track.id: "cancelled"])
        ]
        let tracks = entries.map(\.track)
        // A playlist with no request of its own shows the track once, though two requests hold a failure for it.
        XCTAssertEqual(library.failedSaves(for: tracks, scope: "playlist:new"), [failed])
        XCTAssertEqual(library.saveProgress(for: tracks, scope: "playlist:new").failedTracks, 1)
        // The album also counts the track its own request failed on that the list no longer shows.
        XCTAssertEqual(library.saveProgress(for: tracks, scope: "album").failedTracks, 2)
        // A list that does not show the track counts nothing.
        XCTAssertFalse(library.saveProgress(for: [entries[0].track], scope: "playlist:new").failed)
    }

    func testSaveThatCannotBeWrittenLeavesTheQueuedSavesRunning() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [OfflineSaveRequest(id: "album", library: library, entries: [entries[0]])]
        transfer.saveRetryInterval = .seconds(60)
        // A folder in the queue file's place cannot be replaced, so every write of the queue fails.
        let queue = store.root.appendingPathComponent("offline-saves.json")
        try? FileManager.default.removeItem(at: queue)
        try FileManager.default.createDirectory(at: queue.appendingPathComponent("held"), withIntermediateDirectories: true)
        await transfer.requestSave([entries[1].track], scope: "track:track-2")
        XCTAssertNotNil(transfer.status)
        XCTAssertEqual(transfer.saveRequests.map(\.id), ["album"], "The save that could not be written is not queued")
        try await settled(transfer)
        // Asking stopped the worker and its retry; the album that was already waiting must not be left without either.
        XCTAssertNotNil(transfer.saveRetry)
        transfer.stopSaveWorker()
    }

#if os(macOS)
    func testRepairOfARowWhoseKeyAloneBrokeIsRecordedAsOneUnreadableRow() async throws {
        let (store, entries) = try fixture()
        let library = makeLibrary(localStore: store)
        await library.transfer.restoreHost()
        let host = try XCTUnwrap(library.transfer.hostConnection)
        library.transfer.hostAudioGate.deferRequests(to: host.address.origin, for: .seconds(300))
        try rekeyStoredHostEntry(entries[1].track.id, to: "broken-key", in: store)
        library.transfer.saveRequests = [OfflineSaveRequest(id: "track:track-2", library: host.library, entries: [entries[1]], manual: true)]
        library.transfer.saveRetryInterval = .seconds(60)
        library.transfer.resumeSaves()
        try await settled(library.transfer)
        library.transfer.stopSaveWorker()
        let trace = library.diagnostics.begin(title: "Fixture", track: entries[1].track.id, sha256: nil, library: host.library)
        library.diagnostics.captureConnections(in: trace)
        let events = await library.diagnostics.recent().first?.events ?? []
        // The row has two IDs, its broken key and the track its payload names, and is one row.
        XCTAssertEqual(events.filter { $0.event == "host_catalog_incomplete" }.compactMap { $0.fields["unreadable_entries"] }, ["1"])
    }
#endif

    func testRetryKeepsATrackTheListNoLongerShowsAsFailed() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        // The album failed because one track left the host; the list now shows only the track that remains.
        transfer.saveRequests = [OfflineSaveRequest(id: "album", library: library, entries: [entries[0]], state: .failed,
                                                    trackFailures: ["track-gone": "fixture"])]
        await transfer.requestSave([entries[0].track], scope: "album")
        transfer.stopSaveWorker()
        let retried = try XCTUnwrap(transfer.saveRequests.first)
        XCTAssertEqual(retried.entries.map(\.track.id), [entries[0].track.id])
        XCTAssertEqual(retried.trackFailures, ["track-gone": "fixture"])
        XCTAssertEqual(retried.trackCount, 2)
        XCTAssertNotEqual(retried.state, .complete)
    }

    func testOnlyUnreadableRowsKeepAMissingTrackWaiting() async throws {
        let (store, entries) = try fixture()
        try breakStoredHostEntry(entries[1].track.id, in: store)
        let transfer = try await hostTransfer(store)
        transfer.catalogRepairInterval = .seconds(3600)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        let gone = Track(id: "track-gone", title: "Gone", artist: "Artist", suffix: "wav", size: 3)
        transfer.saveRequests = [OfflineSaveRequest(id: "album", library: library, entries: [],
                                                    unresolved: [entries[1].track, gone], manual: true)]
        let settledState = expectation(description: "worker finished one pass")
        let observation = transfer.$saveRequests.filter { $0.first?.trackFailures.isEmpty == false }.first()
            .sink { _ in settledState.fulfill() }
        transfer.resumeSaves()
        await fulfillment(of: [settledState], timeout: 15)
        observation.cancel()
        transfer.stopSaveWorker()
        let request = try XCTUnwrap(transfer.saveRequests.first)
        // The keyed unreadable row waits; a track that is simply gone does not. The failed one stays listed
        // so a retry can ask for it again.
        XCTAssertEqual(request.trackFailures.keys.sorted(), [gone.id])
        XCTAssertEqual(request.unresolved.map(\.id), [entries[1].track.id, gone.id])
        XCTAssertEqual(request.trackCount, 2)
        XCTAssertEqual(request.state, .waiting)
    }

    func testSaveThatFindsAnotherLibrarysCatalogStoredIsTriedAgain() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        // A switch to another library has been committed and not published yet.
        let database = try store.database()
        let other = try HostConnection(address: HostAddress("https://other.example.test"), library: "other", name: "Other", hosts: [])
        try database.saveHostCatalog(CatalogUpdate(catalog: LocalCatalog(id: "other", name: "Other", entries: entries, source: .host), etag: "other"),
                                     connection: other, replacing: database.hostConnection())
        transfer.saveRequests = [OfflineSaveRequest(id: "album", library: library, entries: [entries[0]])]
        transfer.saveRetryInterval = .seconds(60)
        transfer.resumeSaves()
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.first?.state, .waiting)
        XCTAssertNotNil(transfer.saveRetry, "The save is looked at again instead of waiting for something else to start it")
        transfer.stopSaveWorker()
    }

    func testSaveOfATrackWhoseRowKeyAloneBrokeWaitsForTheRepair() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        try rekeyStoredHostEntry(entries[1].track.id, to: "broken-key", in: store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [OfflineSaveRequest(id: "track:track-2", library: library, entries: [entries[1]], manual: true)]
        transfer.saveRetryInterval = .seconds(60)
        transfer.resumeSaves()
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.first?.state, .waiting)
        transfer.stopSaveWorker()
    }

    func testRowTheWholeCatalogLeftUnreadableFailsUntilAskedAgain() async throws {
        let (store, entries) = try fixture()
        try breakStoredHostEntry(entries[1].track.id, in: store)
        let transfer = try await hostTransfer(store)
        transfer.catalogRepairInterval = .seconds(3600)
        transfer.unrepairableIDs = [entries[1].track.id]
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [OfflineSaveRequest(id: "track", library: library, entries: [],
                                                    unresolved: [entries[1].track], manual: true)]
        let failed = expectation(description: "save failed")
        let observation = transfer.$saveRequests.filter { $0.first?.state == .failed }.first().sink { _ in failed.fulfill() }
        transfer.resumeSaves()
        await fulfillment(of: [failed], timeout: 15)
        observation.cancel()
        transfer.stopSaveWorker()
        let unusable = [entries[1].track.id: String(localized: "This song can't be saved because its details in the host library couldn't be read.")]
        XCTAssertEqual(transfer.saveRequests.first?.trackFailures, unusable)
        // The failure is in the queue file, so it is still there after a restart, when nothing remembers the repair.
        let reopened = LocalTransfer(store: store, pathMonitor: nil)
        XCTAssertEqual(reopened.saveRequests.first?.state, .failed)
        XCTAssertEqual(reopened.saveRequests.first?.trackFailures, unusable)

        // Asking again gives the row another repair, so the save waits for it instead of failing at once.
        await transfer.requestSave([entries[1].track], scope: "track")
        transfer.stopSaveWorker()
        XCTAssertTrue(transfer.unrepairableIDs.isEmpty)
        XCTAssertEqual(transfer.saveRequests.first?.unresolved.map(\.id), [entries[1].track.id])
        XCTAssertEqual(transfer.saveRequests.first?.trackFailures, [:])
        XCTAssertTrue(transfer.saveRequests.first?.isPending ?? false)
    }

    func testTrackMenuDescribesAnAlbumRequestByThatTracksOwnState() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let catalog = try XCTUnwrap(library.localCatalog?.id)
        // Two tracks of the album failed for different reasons; one of them is no longer in the list.
        let album = OfflineSaveRequest(id: "album", library: catalog, entries: Array(entries.prefix(3)),
                                       completed: [entries[0].trackSaveIdentity], state: .failed,
                                       trackFailures: [entries[1].track.id: "own failure", "track-gone": "another track's failure"])
        library.transfer.saveRequests = [album]
        // Saved, so the album's failure is not this track's.
        XCTAssertNil(library.saveRequest(for: [entries[0].track], scope: "track:\(entries[0].track.id)"))
        let failed = library.saveRequest(for: [entries[1].track], scope: "track:\(entries[1].track.id)")
        XCTAssertEqual(failed?.state, .failed)
        XCTAssertEqual(failed?.trackFailures, [entries[1].track.id: "own failure"])
        // The album itself still knows of both.
        XCTAssertEqual(library.saveRequest(for: entries.map(\.track), scope: "album")?.trackFailures.count, 2)
        // Not saved and not failed: it can be saved on its own.
        XCTAssertNil(library.saveRequest(for: [entries[2].track], scope: "track:\(entries[2].track.id)"))
    }

    func testPartialDeletionKeepsLeftoverRequestsFromSavingAgain() async throws {
        let (fixtureStore, entries) = try fixture()
        var store = fixtureStore
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let undeletable = store.fileURL(entries[0])
        store.removeFile = { url in
            if url.lastPathComponent == undeletable.lastPathComponent { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: url)
        }
        let transfer = try await hostTransfer(store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        // One request was still waiting and one had already failed; in both, the track that failed is removed.
        transfer.saveRequests = ["album", "playlist"].map { id in
            OfflineSaveRequest(id: id, library: library, entries: [entries[0], entries[1]],
                               completed: id == "playlist" ? [entries[0].trackSaveIdentity] : [],
                               state: id == "playlist" ? .failed : .waiting, trackFailures: [entries[1].track.id: "fixture"])
        }
        do {
            try await transfer.removeAllSavedAudio()
            XCTFail("Reported success while the file remained")
        } catch LocalMusicError.removalIncomplete {}
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.count, 2)
        for kept in transfer.saveRequests {
            XCTAssertEqual(kept.entries.map(\.track.id), [entries[0].track.id])
            XCTAssertEqual(kept.trackFailures, [:], "The failure of a track whose request was removed does not stay")
            XCTAssertEqual(kept.state, .complete, kept.id)
        }
        XCTAssertNil(transfer.saveWorker)
        let queue = try JSONDecoder().decode([OfflineSaveRequest].self, from: Data(contentsOf: store.root.appendingPathComponent("offline-saves.json")))
        XCTAssertEqual(queue.map(\.state), [.complete, .complete])
        transfer.store.removeFile = { try FileManager.default.removeItem(at: $0) }
    }

    func testQueueWrittenBeforeUnresolvedTracksStillDecodes() throws {
        let (store, entries) = try fixture()
        let entry = String(decoding: try JSONEncoder().encode(entries[0]), as: UTF8.self)
        let old = #"[{"id":"track:track-1","library":"library","entries":["# + entry + #"],"completed":[],"state":"waiting"}]"#
        try store.prepare()
        try Data(old.utf8).write(to: store.root.appendingPathComponent("offline-saves.json"))
        let transfer = LocalTransfer(store: store, pathMonitor: nil)
        let request = try XCTUnwrap(transfer.saveRequests.first)
        XCTAssertEqual(request.entries, [entries[0]])
        XCTAssertTrue(request.unresolved.isEmpty)
        XCTAssertFalse(request.manual)
        XCTAssertEqual(request.trackFailures, [:])
        XCTAssertEqual(request.state, .waiting)
    }

    func testQueueWrittenWithOneErrorForTheRequestKeepsItOnlyForASingleFailedTrack() throws {
        let (store, entries) = try fixture()
        let encoded = try entries.prefix(2).map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        let saved = entries[0].trackSaveIdentity
        // As written before failures were kept per track: the IDs that failed and one message for the request.
        let old = #"[{"id":"album","library":"fixture","entries":["# + encoded.joined(separator: ",")
            + #"],"completed":[""# + saved + #""],"state":"failed","error":"Storage is full","unresolved":[],"manual":true,"#
            + #""failedTracks":["track-2","track-gone"]}]"#
        try Data(old.utf8).write(to: store.root.appendingPathComponent("offline-saves.json"))
        let transfer = LocalTransfer(store: store, pathMonitor: nil)
        let request = try XCTUnwrap(transfer.saveRequests.first)
        XCTAssertEqual(request.state, .failed)
        // The message was the last failure's. With two failed tracks it cannot be given to either, so neither names a cause.
        XCTAssertEqual(request.trackFailures, ["track-2": String(localized: "Couldn't save"), "track-gone": String(localized: "Couldn't save")])
        XCTAssertEqual(request.trackCount, 3)
        // A single failed track is the one the message was about.
        let single = try JSONDecoder().decode([OfflineSaveRequest].self, from: Data(old.replacingOccurrences(of: #","track-gone""#, with: "").utf8))
        XCTAssertEqual(single.first?.trackFailures, ["track-2": "Storage is full"])
        // The queue is written back in the current shape.
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.root.appendingPathComponent("offline-saves.json")))
                                 as? [[String: Any]])
        XCTAssertEqual(file.first?["trackFailures"] as? [String: String], request.trackFailures)
        XCTAssertNil(file.first?["error"])
        XCTAssertNil(file.first?["failedTracks"])
    }

    func testRequestWithATrackGoneFromTheWholeCatalogStaysFailedAfterRestart() async throws {
        let (store, _) = try fixture()
        let transfer = try await hostTransfer(store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        let gone = Track(id: "track-gone", title: "Gone", artist: "Artist", suffix: "mp3", size: 3)
        // The catalog has no unreadable rows, so a track it lacks has left the host.
        transfer.saveRequests = [OfflineSaveRequest(id: "album", library: library, entries: [], unresolved: [gone], manual: true)]
        let failed = expectation(description: "request failed")
        let observation = transfer.$saveRequests.filter { $0.first?.state == .failed }.first().sink { _ in failed.fulfill() }
        transfer.resumeSaves()
        await fulfillment(of: [failed], timeout: 15)
        observation.cancel()
        transfer.stopSaveWorker()
        XCTAssertEqual(transfer.saveRequests.first?.trackFailures.keys.sorted(), [gone.id])

        let reopened = LocalTransfer(store: store, pathMonitor: nil)
        let restored = try XCTUnwrap(reopened.saveRequests.first)
        XCTAssertEqual(restored.state, .failed)
        XCTAssertEqual(restored.trackFailures, transfer.saveRequests.first?.trackFailures)
        XCTAssertEqual(restored.trackCount, 1)

        let shown = makeLibrary(localStore: store)
        await shown.openSavedLocalLibrary()
        shown.transfer.saveRequests = reopened.saveRequests
        let progress = shown.saveProgress(for: [], scope: "album")
        XCTAssertTrue(progress.failed)
        XCTAssertFalse(progress.allSaved)
    }

    func testPartialDeletionKeepsOnlyRequestsForFilesLeftBehind() async throws {
        let (fixtureStore, entries) = try fixture()
        var store = fixtureStore
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let undeletable = store.fileURL(entries[0])
        store.removeFile = { url in
            if url.lastPathComponent == undeletable.lastPathComponent { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: url)
        }
        let transfer = try await hostTransfer(store)
        try breakStoredHostEntry(entries[1].track.id, in: store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [
            OfflineSaveRequest(id: "track:track-1", library: library, entries: [entries[0]],
                               completed: [entries[0].trackSaveIdentity], state: .complete),
            OfflineSaveRequest(id: "track:broken", library: library, entries: [], unresolved: [entries[1].track])
        ]
        do {
            try await transfer.removeAllSavedAudio()
            XCTFail("Reported success while the file remained")
        } catch LocalMusicError.removalIncomplete {}
        try await settled(transfer)
        // The waiting save for the unreadable track is gone, so nothing fetches it again; the request for
        // the file that stayed is kept so a later removal can try it.
        XCTAssertEqual(transfer.saveRequests.map(\.id), ["track:track-1"])
        XCTAssertEqual(transfer.saveRequests.first?.state, .complete)
        let queue = try JSONDecoder().decode([OfflineSaveRequest].self, from: Data(contentsOf: store.root.appendingPathComponent("offline-saves.json")))
        XCTAssertEqual(queue.map(\.id), ["track:track-1"])
        XCTAssertTrue(queue.allSatisfy { $0.unresolved.isEmpty })
        XCTAssertNil(transfer.saveWorker)
        transfer.store.removeFile = { try FileManager.default.removeItem(at: $0) }
    }

    func testDeletingAllSavedMusicDoesNotWaitForAHostRefresh() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let transfer = try await hostTransfer(store)
        transfer.busy = true
        defer { transfer.busy = false }
        try await transfer.removeAllSavedAudio()
        XCTAssertTrue(try store.database().savedAudioPinList().isEmpty)
    }

    func testDeletingAllSavedMusicStopsOnlyPlaybackFromTheSavedFolder() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        library.current = library.tracks.first { $0.id == entries[0].track.id }
        library.playing = true
        library.transfer.playbackCache.protectedURL = library.transfer.playbackCache.store.fileURL(entries[1])
        await library.removeAllSavedMusic()
        XCTAssertTrue(library.playing, "Audio from the playback cache keeps playing")
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        library.transfer.playbackCache.protectedURL = store.fileURL(entries[0])
        await library.removeAllSavedMusic()
        XCTAssertFalse(library.playing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(entries[0]).path))
    }

    func testRemovingOneSaveComparesTheAudioThePlayerHolds() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let track = try XCTUnwrap(library.tracks.first { $0.id == entries[0].track.id })
        library.current = track
        library.playing = true
        // The player still holds audio from before a catalog update gave this track new content.
        library.transfer.playbackCache.protectedURL = library.transfer.playbackCache.store.fileURL(entries[1])
        library.removeLocalCopies([track])
        try await waitFor { library.pendingLocalCopyRemovals.isEmpty }
        XCTAssertTrue(library.playing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(entries[0]).path))
    }

    func testRemovingOneSaveStopsTheSavedFileItPlaysUnderAnEarlierExtension() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let track = try XCTUnwrap(library.tracks.first { $0.id == entries[0].track.id })
        library.current = track
        library.playing = true
        // The player opened the same audio saved before a catalog update changed its extension.
        let earlier = store.root.appendingPathComponent(entries[0].sha256 + ".mp3")
        try Data(repeating: 1, count: 1024).write(to: earlier)
        library.transfer.playbackCache.protectedURL = earlier
        library.removeLocalCopies([track])
        try await waitFor { library.pendingLocalCopyRemovals.isEmpty }
        XCTAssertFalse(library.playing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: earlier.path))
    }

    func testRemovingOneSaveKeepsPlayingAudioAnotherSaveStillHolds() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        // Another track saved the same audio, so its file stays.
        try store.database().saveAudioPin(LocalEntry(track: Track(id: "track-other", title: "Other", artist: "Artist", suffix: "wav", size: 1024),
                                                      sha256: entries[0].sha256, artwork: nil))
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let track = try XCTUnwrap(library.tracks.first { $0.id == entries[0].track.id })
        library.current = track
        library.playing = true
        library.transfer.playbackCache.protectedURL = store.fileURL(entries[0])
        library.removeLocalCopies([track])
        try await waitFor { library.pendingLocalCopyRemovals.isEmpty }
        XCTAssertTrue(library.playing)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL(entries[0]).path))
        XCTAssertFalse(try store.database().hasAudioPin(entries[0]))
    }

    func testRemovingOneSaveKeepsPlayingTheCacheCopyOfTheSameAudio() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let track = try XCTUnwrap(library.tracks.first { $0.id == entries[0].track.id })
        library.current = track
        library.playing = true
        try library.transfer.playbackCache.store.prepare()
        let cached = library.transfer.playbackCache.store.fileURL(entries[0])
        try Data(repeating: 1, count: 1024).write(to: cached)
        library.transfer.playbackCache.protectedURL = cached
        // The player has the cache file open but is still preparing it.
        library.loading = true
        library.removeLocalCopies([track])
        try await waitFor { library.pendingLocalCopyRemovals.isEmpty }
        XCTAssertTrue(library.playing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(entries[0]).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cached.path))
    }

    func testRemovingOneSaveKeepsAudioAnotherLibraryStillWantsToSave() throws {
        let (store, entries) = try fixture(host: false)
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        let transfer = makeTransfer(store: store)
        var shared = entries[0]
        shared.track.id = "other-library-track"
        transfer.saveRequests = [OfflineSaveRequest(id: "track:other", library: "other-library", entries: [shared])]
        try transfer.removeSavedCopy(entries[0])
        XCTAssertTrue(try store.database().savedAudioPinList().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL(entries[0]).path))
    }

    func testSaveStoppedRightAfterItsFileMovesStillPinsTheFile() async throws {
        var (store, entries) = try fixture()
        let placed = DispatchSemaphore(value: 0)
        let hold = DispatchSemaphore(value: 0)
        // Released on every exit, so a failure cannot leave the shared catalog queue blocked for later tests.
        defer { hold.signal() }
        store.afterPlacingFile = { _ in placed.signal(); hold.wait() }
        let transfer = try await hostTransfer(store)
        var announced = 0
        transfer.onSaved = { announced += 1 }
        try cache(entries[0], transfer: transfer, number: 1)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [OfflineSaveRequest(id: "track:track-1", library: library, entries: [entries[0]])]
        transfer.resumeSaves(explicit: "track:track-1")
        let worker = transfer.saveWorker
        let moved = await Task.detached { placed.wait(timeout: .now() + 15) }.value
        guard moved == .success else { return XCTFail("The cached file was not placed") }
        // Stopping the worker cancels it between the move and the records.
        transfer.stopSaveWorker()
        hold.signal()
        await worker?.value
        XCTAssertTrue(store.hasFile(entries[0]))
        XCTAssertEqual(try store.database().savedAudioPinList(), [SavedAudioPin(track: entries[0].track.id, hash: entries[0].sha256)])
        // The library learns of the saved file even though the worker stopped before recording its progress.
        XCTAssertEqual(announced, 1)
    }

    func testRemovingASavedCopyWaitsForAWorkerStoppedWhilePlacingIt() async throws {
        var (store, entries) = try fixture()
        let placed = DispatchSemaphore(value: 0)
        let hold = DispatchSemaphore(value: 0)
        defer { hold.signal() }
        store.afterPlacingFile = { _ in placed.signal(); hold.wait() }
        let transfer = try await hostTransfer(store)
        try cache(entries[0], transfer: transfer, number: 1)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [OfflineSaveRequest(id: "track:track-1", library: library, entries: [entries[0]])]
        transfer.resumeSaves(explicit: "track:track-1")
        let moved = await Task.detached { placed.wait(timeout: .now() + 15) }.value
        guard moved == .success else { return XCTFail("The cached file was not placed") }
        // Going to the background stops the worker while it is placing the file. Removing one saved copy runs on
        // the main actor, so it waits until the stopped worker can no longer bring the file and its pin back.
        transfer.setSavesBackgrounded(true)
        XCTAssertNil(transfer.saveWorker)
        XCTAssertFalse(transfer.readyForLocalCopyRemoval)
        hold.signal()
        try await waitFor { transfer.readyForLocalCopyRemoval }
        try transfer.cancelSaves(containing: [entries[0].track])
        try transfer.removeSavedCopy(entries[0])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(entries[0]).path))
        XCTAssertTrue(try store.database().savedAudioPinList().isEmpty)
    }

    func testDeletionThatFailsAtThePinsLeavesNoRequestToSaveAgain() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        try store.database().recordReceived(entries[0])
        // A file whose save stopped before its pin in an earlier version has a receipt and no pin.
        try Data(repeating: 2, count: 1024).write(to: store.fileURL(entries[1]))
        try store.database().recordReceived(entries[1])
        // A verification can outlive its file and pin as well.
        try store.database().recordVerifiedAudio(store.fileURL(entries[2]), stamp: "fixture", hash: entries[2].sha256)
        let transfer = try await hostTransfer(store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        var request = OfflineSaveRequest(id: "album:fixture", library: library, entries: entries)
        request.completed = [entries[0].trackSaveIdentity]
        transfer.saveRequests = [request]
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(store.root.appendingPathComponent("catalog.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = "CREATE TRIGGER reject_unpin BEFORE DELETE ON shared_audio_saves BEGIN SELECT RAISE(FAIL, 'fixture'); END"
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        do {
            try await transfer.removeAllSavedAudio()
            XCTFail("The removal should report the database error")
        } catch {}
        XCTAssertFalse(transfer.saveRequests.contains(where: \.isPending))
        XCTAssertNil(transfer.saveWorker)
        let stored = try JSONDecoder().decode([OfflineSaveRequest].self,
            from: Data(contentsOf: store.root.appendingPathComponent("offline-saves.json")))
        XCTAssertFalse(stored.contains(where: \.isPending))
        // The files went, and the records stayed with the failed transaction.
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(entries[0]).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(entries[1]).path))
        XCTAssertEqual(rowCount(db, "SELECT COUNT(*) FROM received_files"), 2)
        XCTAssertEqual(rowCount(db, "SELECT COUNT(*) FROM verified_audio_files"), 1)
        // Asking again once the database accepts the change also forgets the records of files already gone.
        XCTAssertEqual(sqlite3_exec(db, "DROP TRIGGER reject_unpin", nil, nil, nil), SQLITE_OK)
        try await transfer.removeAllSavedAudio()
        XCTAssertEqual(rowCount(db, "SELECT COUNT(*) FROM received_files"), 0)
        XCTAssertEqual(rowCount(db, "SELECT COUNT(*) FROM verified_audio_files"), 0)
        XCTAssertTrue(try store.database().savedAudioPinList().isEmpty)
    }

    func testDeletionThatFailsAtTheRecordsKeepsThePins() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        try store.database().recordVerifiedAudio(store.fileURL(entries[0]), stamp: "fixture", hash: entries[0].sha256)
        let transfer = try await hostTransfer(store)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(store.root.appendingPathComponent("catalog.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = "CREATE TRIGGER reject_forget BEFORE DELETE ON verified_audio_files BEGIN SELECT RAISE(FAIL, 'fixture'); END"
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        do {
            try await transfer.removeAllSavedAudio()
            XCTFail("The removal should report the database error")
        } catch {}
        // The removal reached the records: the file went before the transaction.
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(entries[0]).path))
        // The pins go in the same transaction as the records, so they stay together for the next removal.
        XCTAssertEqual(try store.database().savedAudioPinList().map(\.hash), [entries[0].sha256])
        XCTAssertEqual(rowCount(db, "SELECT COUNT(*) FROM verified_audio_files"), 1)
    }

    private func rowCount(_ db: OpaquePointer?, _ sql: String) -> Int32 {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return -1 }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return -1 }
        return sqlite3_column_int(statement, 0)
    }

    func testRemovingTheTrackThatFailedEndsItsRequest() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        // Two tracks failed, one of them a row that stayed unreadable.
        transfer.saveRequests = [OfflineSaveRequest(id: "album:fixture", library: library, entries: Array(entries[0...1]),
                                                    completed: [entries[0].trackSaveIdentity], state: .failed, unresolved: [entries[2].track],
                                                    trackFailures: [entries[1].track.id: "fixture", entries[2].track.id: "other"])]
        try transfer.cancelSaves(containing: [entries[1].track])
        var updated = try XCTUnwrap(transfer.saveRequests.first)
        // The message of the removed track goes with it; the other track's failure stays.
        XCTAssertEqual(updated.trackFailures, [entries[2].track.id: "other"])
        XCTAssertEqual(updated.state, .failed)
        try transfer.cancelSaves(containing: [entries[2].track])
        updated = try XCTUnwrap(transfer.saveRequests.first)
        XCTAssertEqual(updated.trackFailures, [:])
        XCTAssertTrue(updated.unresolved.isEmpty)
        XCTAssertEqual(updated.state, .complete)
    }

    func testSavedFileWhosePinCannotBeWrittenIsRemovedAgain() async throws {
        var (store, entries) = try fixture()
        // Records that the file really was moved into place, so the assertions below cover the removal.
        let placedFiles = Box<[URL]>([])
        store.afterPlacingFile = { url in placedFiles.value.append(url) }
        let transfer = try await hostTransfer(store)
        try cache(entries[0], transfer: transfer, number: 1)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(store.root.appendingPathComponent("catalog.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = "CREATE TRIGGER reject_pin BEFORE INSERT ON shared_audio_saves BEGIN SELECT RAISE(FAIL, 'fixture'); END"
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [OfflineSaveRequest(id: "track:track-1", library: library, entries: [entries[0]])]
        transfer.resumeSaves(explicit: "track:track-1")
        await transfer.saveWorker?.value
        XCTAssertEqual(placedFiles.value, [store.fileURL(entries[0])])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(entries[0]).path))
        XCTAssertTrue(try store.database().savedAudioPinList().isEmpty)
        XCTAssertEqual(transfer.saveRequests.map(\.state), [.failed])
        XCTAssertEqual(transfer.saveRequests.first?.trackFailures[entries[0].track.id]?.contains("fixture"), true,
                       "The pin trigger caused the failure")
        // The receipt and the verification were written in the same transaction as the pin, so they are gone too.
        let hash = entries[0].sha256
        XCTAssertEqual(rowCount(db, "SELECT COUNT(*) FROM received_files WHERE sha256 = '\(hash)'"), 0)
        XCTAssertEqual(rowCount(db, "SELECT COUNT(*) FROM verified_audio_files WHERE hash = '\(hash)'"), 0)
        // The same save writes both once the pin is accepted, so their absence above is the rollback's doing.
        XCTAssertEqual(sqlite3_exec(db, "DROP TRIGGER reject_pin", nil, nil, nil), SQLITE_OK)
        transfer.saveRequests = [OfflineSaveRequest(id: "track:track-1", library: library, entries: [entries[0]])]
        transfer.resumeSaves(explicit: "track:track-1")
        await transfer.saveWorker?.value
        XCTAssertEqual(rowCount(db, "SELECT COUNT(*) FROM received_files WHERE sha256 = '\(hash)'"), 1)
        XCTAssertEqual(rowCount(db, "SELECT COUNT(*) FROM verified_audio_files WHERE hash = '\(hash)'"), 1)
        XCTAssertTrue(try store.database().hasAudioPin(entries[0]))
    }

    func testCancelledSaveReleasesTheCacheFileItWasReading() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        try cache(entries[0], transfer: transfer, number: 1)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [OfflineSaveRequest(id: "track:track-1", library: library, entries: [entries[0]])]
        transfer.resumeSaves(explicit: "track:track-1")
        let worker = transfer.saveWorker
        await Task.yield()
        transfer.stopSaveWorker()
        await worker?.value
        XCTAssertTrue(transfer.playbackCache.protectedPaths.isEmpty)
    }

    func testRestoreRunsAgainWhenTheAppReturnsDuringARestore() async throws {
        let (store, entries) = try fixture()
        _ = try store.database().forgetHost()
        let library = makeLibrary(localStore: store)
        let latch = Latch()
        var attempts = 0
        library.transfer.beforeRestoringHost = {
            attempts += 1
            if attempts == 1 { await latch.wait() }
        }
        let first = Task { await library.restoreLibrary() }
        try await waitFor { attempts == 1 }
        // Going to the background cancels the restore; returning to the foreground asks for it again.
        library.transfer.cancel()
        let second = Task { await library.restoreLibrary() }
        try await Task.sleep(for: .milliseconds(50))
        latch.open()
        await first.value
        await second.value
        // Opening the retained catalog reads the host state once more after the retry.
        XCTAssertGreaterThanOrEqual(attempts, 2)
        XCTAssertEqual(library.localCatalog?.source, .host)
        XCTAssertEqual(library.tracks.count, entries.count)
    }

    func testRetainedCatalogWithAnUnreadableEntryStillOpensItsSavedMusic() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        _ = try store.database().forgetHost()
        try breakStoredHostEntry(entries[1].track.id, in: store)
        let library = makeLibrary(localStore: store)
        await library.restoreLibrary()
        XCTAssertEqual(library.localCatalog?.source, .host)
        XCTAssertEqual(Set(library.tracks.map(\.id)), [entries[0].track.id, entries[2].track.id])
        try await waitFor { library.localFiles[entries[0].track.id] != nil }
        let url = try await library.transfer.playbackFile(entries[0].track, allowAcquisition: false)
        XCTAssertEqual(url.resolvingSymlinksInPath().path, store.fileURL(entries[0]).resolvingSymlinksInPath().path)
    }

    func testRestoreRetriesAfterTheTaskThatStartedItIsCancelled() async throws {
        let (store, entries) = try fixture()
        _ = try store.database().forgetHost()
        let library = makeLibrary(localStore: store)
        let latch = Latch()
        var attempts = 0
        library.transfer.beforeRestoringHost = {
            attempts += 1
            if attempts == 1 { await latch.wait() }
        }
        let first = Task { await library.restoreLibrary() }
        try await waitFor { attempts == 1 }
        library.transfer.cancel()
        // The window task that started the restore ends; a later call must still finish the restore.
        first.cancel()
        let second = Task { await library.restoreLibrary() }
        try await Task.sleep(for: .milliseconds(50))
        latch.open()
        await first.value
        await second.value
        XCTAssertEqual(library.localCatalog?.source, .host)
        XCTAssertEqual(library.tracks.count, entries.count)
    }

    func testFailedRestoreRunsAgainOnTheNextActivation() async throws {
        let (store, entries) = try fixture()
        _ = try store.database().forgetHost()
        let library = makeLibrary(localStore: store)
        var attempts = 0
        library.transfer.beforeRestoringHost = {
            attempts += 1
            if attempts == 1 { library.transfer.cancel() }
        }
        await library.restoreLibrary()
        XCTAssertNil(library.localCatalog)
        // The Mac calls this whenever the app becomes active.
        await library.restoreLibrary()
        XCTAssertEqual(library.localCatalog?.source, .host)
        XCTAssertEqual(library.tracks.count, entries.count)
        let restored = attempts
        await library.restoreLibrary()
        XCTAssertEqual(attempts, restored)
    }

    func testDeletingAllSavedMusicCoversUnpinnedFilesAndWaitingRequests() async throws {
        let (store, entries) = try fixture()
        let leftover = store.root.appendingPathComponent(String(repeating: "d", count: 64) + ".mp3")
        try Data(repeating: 9, count: 256).write(to: leftover)
        let transfer = try await hostTransfer(store)
        await transfer.refreshSavedAudio()
        XCTAssertTrue(transfer.savedAudio.pins.isEmpty)
        XCTAssertEqual(transfer.savedAudio.unpinnedFiles, 1)
        XCTAssertEqual(transfer.savedAudio.bytes, 256)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [OfflineSaveRequest(id: "track:track-1", library: library, entries: [entries[0]], state: .wifi)]

        try await transfer.removeAllSavedAudio()

        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path))
        XCTAssertTrue(transfer.saveRequests.isEmpty)
        XCTAssertEqual(transfer.savedAudio, SavedAudioSummary())
    }

    func testDeletingAllSavedMusicLeavesADirectoryWithAnAudioName() async throws {
        let (store, _) = try fixture()
        let directory = store.root.appendingPathComponent(String(repeating: "f", count: 64) + ".mp3")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let inside = directory.appendingPathComponent("inside")
        try Data([1]).write(to: inside)
        let transfer = try await hostTransfer(store)
        await transfer.refreshSavedAudio()
        XCTAssertEqual(transfer.savedAudio.unpinnedFiles, 0)

        try await transfer.removeAllSavedAudio()

        XCTAssertTrue(FileManager.default.fileExists(atPath: inside.path))
    }

    func testUsageCountsEveryFileOfTheSameAudio() async throws {
        let (store, entries) = try fixture()
        let bytes = Data(repeating: 1, count: 1024)
        try bytes.write(to: store.fileURL(entries[0]))
        try bytes.write(to: store.root.appendingPathComponent(entries[0].sha256 + ".audio"))
        try store.database().saveAudioPin(entries[0])
        let transfer = try await hostTransfer(store)
        await transfer.refreshSavedAudio()
        XCTAssertEqual(transfer.savedAudio.bytes, 2048)
    }

    func testBusyTransferReportsRemovalBusyInsteadOfInvalidData() throws {
        let (store, entries) = try fixture(host: false)
        let transfer = makeTransfer(store: store)
        transfer.busy = true
        XCTAssertThrowsError(try transfer.removeSavedCopy(entries[0])) { error in
            guard case LocalMusicError.transferBusy = error else {
                return XCTFail("Expected transferBusy, received \(error)")
            }
        }
        transfer.busy = false
        let invalid = LocalEntry(track: entries[0].track, sha256: "invalid", artwork: nil)
        XCTAssertThrowsError(try transfer.removeSavedCopy(invalid)) { error in
            guard case LocalMusicError.invalidData = error else {
                return XCTFail("Expected invalidData, received \(error)")
            }
        }
    }

    func testConfirmedRemovalResumesAfterSaveWorkerFinishesWithoutBusyChanging() async throws {
        let (store, entries) = try fixture()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try Data(repeating: 2, count: 1024).write(to: store.fileURL(entries[1]))
        try store.database().saveAudioPin(entries[0])
        try store.database().saveAudioPin(entries[1])
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        library.transfer.setSavesBackgrounded(true)
        try cache(entries[2], transfer: library.transfer, number: 3)
        await library.transfer.requestSave([entries[2].track], scope: "track:track-3")
        library.transfer.setSavesBackgrounded(false)

        XCTAssertFalse(library.transfer.busy)
        XCTAssertNotNil(library.transfer.saveWorker)
        XCTAssertFalse(library.transfer.readyForLocalCopyRemoval)
        library.removeLocalCopies([entries[0].track])
        XCTAssertTrue(library.isLocalCopyRemovalPending(entries[0].track))
        XCTAssertTrue(store.hasFile(entries[0]))
        XCTAssertTrue(library.hasManagedCopy(entries[1].track))
        XCTAssertNotNil(library.transfer.saveWorker, "Confirmation must not cancel the active save")

        let completed = expectation(description: "Removal resumes after the real save worker finishes")
        let observation = library.$pendingLocalCopyRemovals.dropFirst().filter { $0.isEmpty }.prefix(1).sink { _ in
            completed.fulfill()
        }
        defer { observation.cancel() }
        await fulfillment(of: [completed], timeout: 2)

        await library.inventoryTask?.value
        XCTAssertFalse(library.transfer.busy)
        XCTAssertNil(library.transfer.saveWorker)
        XCTAssertTrue(library.transfer.readyForLocalCopyRemoval)
        XCTAssertTrue(library.pendingLocalCopyRemovals.isEmpty)
        XCTAssertFalse(store.hasFile(entries[0]))
        XCTAssertFalse(library.hasManagedCopy(entries[0].track))
        XCTAssertTrue(store.hasFile(entries[1]))
        XCTAssertTrue(library.hasManagedCopy(entries[1].track))
        XCTAssertTrue(store.hasFile(entries[2]))
        XCTAssertEqual(library.saveRequest(for: [entries[2].track], scope: "track:track-3")?.state, .complete)
        XCTAssertNil(library.message)
    }

    private func fixture(host: Bool = true) throws -> (LocalMusicStore, [LocalEntry]) {
        let store = LocalMusicStore(root: root.appendingPathComponent("library"))
        let entries = (1...3).map { number in
            let bytes = Data(repeating: UInt8(number), count: 1024)
            return LocalEntry(track: Track(id: "track-\(number)", title: "Track \(number)", artist: "Artist", album: "Album",
                suffix: "wav", size: UInt64(bytes.count)), sha256: LocalMusicStore.digest(bytes), artwork: nil)
        }
        if host { try saveHostFixture(entries, in: store) } else { try store.prepare() }
        return (store, entries)
    }

    private func hostTransfer(_ store: LocalMusicStore) async throws -> LocalTransfer {
        let transfer = makeTransfer(store: store)
        await transfer.restoreHost()
        let host = try XCTUnwrap(transfer.hostConnection)
        transfer.hostAudioGate.deferRequests(to: host.address.origin, for: .seconds(300))
        return transfer
    }

    func testSaveControlsFollowDisplayedCatalogSource() async throws {
        let (store, entries) = try fixture(host: false)
        let library = makeLibrary(localStore: store)
        XCTAssertFalse(library.showsOfflineSaveControls)
        try saveHostFixture(entries, in: store)
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        await library.openSavedLocalLibrary()
        XCTAssertTrue(library.showsOfflineSaveControls)
        try await library.transfer.disconnectHost()
        XCTAssertTrue(library.transfer.retainsHostCatalog)
        XCTAssertTrue(library.showsOfflineSaveControls)
        await library.inventoryTask?.value
        XCTAssertTrue(library.canRemoveLocalCopy(entries[0].track))
        await library.transfer.requestSave([entries[1].track], scope: "track:track-2")
        XCTAssertEqual(library.saveRequest(for: [entries[1].track], scope: "track:track-2")?.state, .waiting)
        library.removeLocalCopies([entries[0].track])
        await library.inventoryTask?.value
        XCTAssertFalse(library.canRemoveLocalCopy(entries[0].track))
        XCTAssertFalse(try store.database().hasAudioPin(entries[0]))
        XCTAssertFalse(store.hasFile(entries[0]))
    }

    func testRequestSaveRefusesWithoutHostCatalog() async throws {
        let (store, entries) = try fixture(host: false)
        let transfer = makeTransfer(store: store)
        transfer.setSavesBackgrounded(true)
        await transfer.requestSave([entries[0].track], scope: "track:track-1")
        XCTAssertTrue(transfer.saveRequests.isEmpty)
        XCTAssertTrue(makeTransfer(store: store).saveRequests.isEmpty)
    }

    func testRestoredHostSaveKeepsWaitingForRetry() async throws {
        let (store, entries) = try fixture()
        let request = OfflineSaveRequest(id: "album:fixture", library: "fixture", entries: entries)
        try JSONEncoder().encode([request]).write(to: store.root.appendingPathComponent("offline-saves.json"))
        let transfer = try await hostTransfer(store)
        transfer.resumeSaves()
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.map(\.state), [.waiting])
        XCTAssertNotNil(transfer.saveRetry)
    }

    private func cache(_ entry: LocalEntry, transfer: LocalTransfer, number: UInt8) throws {
        try transfer.playbackCache.store.prepare()
        try Data(repeating: number, count: 1024).write(to: transfer.playbackCache.store.fileURL(entry))
    }

    private func settled(_ transfer: LocalTransfer) async throws {
        for _ in 0..<400 {
            if transfer.saveWorker == nil && transfer.stoppingSaveWorkers.isEmpty { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Save worker did not settle")
    }

    private func lockCatalog(_ store: LocalMusicStore) throws -> OpaquePointer {
        var writer: OpaquePointer?
        guard sqlite3_open(store.root.appendingPathComponent("catalog.sqlite").path, &writer) == SQLITE_OK,
              let writer else { sqlite3_close(writer); throw LocalMusicError.invalidData }
        guard sqlite3_exec(writer, "BEGIN EXCLUSIVE", nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(writer)
            throw LocalMusicError.invalidData
        }
        return writer
    }

    func testEmptySaveQueueDoesNotReadUnavailableCatalogOnForeground() async throws {
        let (store, _) = try fixture()
        let transfer = makeTransfer(store: store)
        transfer.setSavesBackgrounded(true)
        try Data("unavailable catalog".utf8).write(to: store.root.appendingPathComponent("catalog.sqlite"), options: .atomic)
        let status = transfer.status
        transfer.setSavesBackgrounded(false)
        try await settled(transfer)
        XCTAssertEqual(transfer.status, status)
        XCTAssertTrue(transfer.saveRequests.isEmpty)
    }

    func testHealthySaveCompletesWhileAnUnreadableTrackWaits() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        try breakStoredHostEntry(entries[1].track.id, in: store)
        try cache(entries[0], transfer: transfer, number: 1)
        let library = try XCTUnwrap(transfer.hostConnection?.library)
        transfer.saveRequests = [
            OfflineSaveRequest(id: "track:broken", library: library, entries: [entries[1]]),
            OfflineSaveRequest(id: "track:healthy", library: library, entries: [entries[0]])
        ]
        transfer.saveRetryInterval = .seconds(60)
        transfer.resumeSaves()
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.map(\.state), [.waiting, .complete])
        XCTAssertNotNil(transfer.saveRetry, "The unreadable track waits for the next try")
        transfer.saveRetry?.cancel()
    }

    func testPendingSaveRetriesAfterUnreadableSnapshotRecovers() async throws {
        let (store, entries) = try fixture()
        let transfer = makeTransfer(store: store)
        await transfer.restoreHost()
        let writer = try lockCatalog(store)
        defer { sqlite3_close(writer) }
        XCTAssertEqual(sqlite3_exec(writer, "UPDATE host_entries SET payload = 'unreadable'; COMMIT", nil, nil, nil), SQLITE_OK)
        try cache(entries[0], transfer: transfer, number: 1)
        transfer.saveRequests = [OfflineSaveRequest(id: "waiting", library: "fixture", entries: [entries[0]])]
        transfer.saveRetryInterval = .milliseconds(250)
        transfer.resumeSaves()
        try await settled(transfer)
        let retry = try XCTUnwrap(transfer.saveRetry)
        try saveHostFixture(entries, in: store)
        await retry.value
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.first?.state, .complete)
    }

    func testCatalogContentionDoesNotPreventMainActorFromReleasingWriter() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        transfer.setSavesBackgrounded(true)
        try cache(entries[0], transfer: transfer, number: 1)
        await transfer.requestSave([entries[0].track], scope: "track:track-1")
        let writer = try lockCatalog(store)
        defer { sqlite3_close(writer) }
        let started = ContinuousClock.now
        let unlock = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(sqlite3_exec(writer, "COMMIT", nil, nil, nil), SQLITE_OK)
            XCTAssertLessThan(started.duration(to: .now), .seconds(2), "Catalog I/O must not hold the main actor until SQLite times out")
        }
        transfer.setSavesBackgrounded(false)
        try await unlock.value
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.first?.state, .complete, transfer.status ?? "")
        XCTAssertTrue(store.hasFile(entries[0]))
    }

    func testSaveStartWaitsForCatalogWithoutBlockingMainActor() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        transfer.setSavesBackgrounded(true)
        try cache(entries[0], transfer: transfer, number: 1)
        let writer = try lockCatalog(store)
        defer { sqlite3_close(writer) }
        let started = ContinuousClock.now
        let save = Task { await transfer.requestSave([entries[0].track], scope: "track:track-1") }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(sqlite3_exec(writer, "COMMIT", nil, nil, nil), SQLITE_OK)
        XCTAssertLessThan(started.duration(to: .now), .seconds(2))
        await save.value
        transfer.setSavesBackgrounded(false)
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.first?.state, .complete, transfer.status ?? "")
    }

    func testCancelDuringRetryPreparationDoesNotRecreateSaveIntent() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        transfer.setSavesBackgrounded(true)
        await transfer.requestSave([entries[0].track], scope: "track:track-1")
        let request = try XCTUnwrap(transfer.saveRequests.first)
        let writer = try lockCatalog(store)
        defer { sqlite3_close(writer) }
        let retry = Task { await transfer.requestSave([entries[0].track], scope: request.id) }
        try await Task.sleep(for: .milliseconds(100))
        transfer.cancelSave(request)
        XCTAssertEqual(sqlite3_exec(writer, "COMMIT", nil, nil, nil), SQLITE_OK)
        await retry.value
        transfer.setSavesBackgrounded(false)
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.first?.state, .cancelled)
        XCTAssertFalse(store.hasFile(entries[0]))
        let restored = try await hostTransfer(store)
        XCTAssertEqual(restored.saveRequests.first?.state, .cancelled)
    }

    func testOfflineIntentAndPartialResultsSurviveRestartAndAlbumGrowth() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        try cache(entries[0], transfer: transfer, number: 1)
        await transfer.requestSave(Array(entries.prefix(2)).map(\.track), scope: "album:fixture")
        try await settled(transfer)
        let request = try XCTUnwrap(transfer.saveRequests.first)
        XCTAssertEqual(request.state, .waiting)
        XCTAssertEqual(request.entries.count, 2)
        XCTAssertEqual(request.completed, [entries[0].trackSaveIdentity])
        XCTAssertTrue(store.hasFile(entries[0]))
        XCTAssertFalse(store.hasFile(entries[1]))
        transfer.stopSaveWorker()
        let restored = try await hostTransfer(store)
        XCTAssertEqual(restored.saveRequests.first?.entries.count, 2, "Later album additions are not automatically requested")
        XCTAssertEqual(restored.saveRequests.first?.completed, [entries[0].trackSaveIdentity])
        try cache(entries[1], transfer: restored, number: 2)
        restored.resumeSaves()
        try await settled(restored)
        XCTAssertEqual(restored.saveRequests.first?.state, .complete)
        XCTAssertTrue(store.hasFile(entries[1]))
        XCTAssertFalse(store.hasFile(entries[2]))
        let firstDate = try FileManager.default.attributesOfItem(atPath: store.fileURL(entries[0]).path)[.modificationDate] as? Date
        try cache(entries[2], transfer: restored, number: 3)
        await restored.requestSave(entries.map(\.track), scope: "album:fixture")
        try await settled(restored)
        XCTAssertEqual(restored.saveRequests.first?.completed.count, 3)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: store.fileURL(entries[0]).path)[.modificationDate] as? Date, firstDate)
    }

    func testCancelRetainsCompletedAudioAndDoesNotResumeRemainingItems() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        try cache(entries[0], transfer: transfer, number: 1)
        await transfer.requestSave(entries.map(\.track), scope: "album:fixture")
        try await settled(transfer)
        transfer.cancelSave(try XCTUnwrap(transfer.saveRequests.first))
        try cache(entries[1], transfer: transfer, number: 2)
        transfer.resumeSaves()
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.first?.state, .cancelled)
        XCTAssertTrue(store.hasFile(entries[0]))
        XCTAssertFalse(store.hasFile(entries[1]))
        let restored = try await hostTransfer(store)
        XCTAssertEqual(restored.saveRequests.first?.state, .cancelled)
    }

    func testRemovingOneTrackKeepsOtherAlbumSaveIntentAfterRestart() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        try cache(entries[0], transfer: transfer, number: 1)
        await transfer.requestSave(entries.map(\.track), scope: "album:fixture")
        try await settled(transfer)
        try transfer.cancelSaves(containing: [entries[1].track])
        let restored = try await hostTransfer(store)
        let request = try XCTUnwrap(restored.saveRequests.first)
        XCTAssertEqual(request.entries.map { $0.track.id }, ["track-1", "track-3"])
        XCTAssertEqual(request.completed, [entries[0].trackSaveIdentity])
        XCTAssertEqual(request.state, .waiting)
        try cache(entries[2], transfer: restored, number: 3)
        restored.resumeSaves()
        try await settled(restored)
        XCTAssertEqual(restored.saveRequests.first?.state, .complete)
        XCTAssertTrue(store.hasFile(entries[0]))
        XCTAssertFalse(store.hasFile(entries[1]))
        XCTAssertTrue(store.hasFile(entries[2]))
    }

    func testRemovingOneRegistrationKeepsSharedHashCompletionForOtherRegistration() async throws {
        let (store, entries) = try fixture(host: false)
        var other = entries[0]
        other.track.id = "other-registration"
        let registrations = [entries[0], other, entries[1]]
        try saveHostFixture(registrations, in: store)
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(other))
        let legacyQueue = [OfflineSaveRequest(id: "album:fixture", library: "fixture", entries: registrations,
                                              completed: [other.sha256])]
        try JSONEncoder().encode(legacyQueue).write(to: store.root.appendingPathComponent("offline-saves.json"))
        let transfer = makeTransfer(store: store)
        try transfer.cancelSaves(containing: [entries[0].track])
        let restored = makeTransfer(store: store)
        let request = try XCTUnwrap(restored.saveRequests.first)
        XCTAssertEqual(request.entries.map { $0.track.id }, [other.track.id, entries[1].track.id])
        XCTAssertEqual(request.completed, [entries[0].sha256])
        XCTAssertEqual(request.state, .waiting)
        XCTAssertEqual(try LocalMusicStore.digest(file: store.fileURL(other)), other.sha256)
    }

    func testWaitingAlbumStillProtectsLaterCachedTracks() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        try cache(entries[2], transfer: transfer, number: 3)
        await transfer.requestSave(entries.map(\.track), scope: "album:fixture")
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.first?.state, .waiting)
        XCTAssertTrue(store.hasFile(entries[2]))
        XCTAssertEqual(transfer.saveRequests.first?.completed, [entries[2].trackSaveIdentity])
    }

    func testFailurePreservesSuccessAndRetryUsesCurrentCatalog() async throws {
        let (store, entries) = try fixture()
        let transfer = try await hostTransfer(store)
        transfer.setSavesBackgrounded(true)
        await transfer.requestSave(Array(entries.prefix(2)).map(\.track), scope: "album:fixture")
        try saveHostFixture([entries[0], entries[2]], in: store)
        try cache(entries[0], transfer: transfer, number: 1)
        transfer.setSavesBackgrounded(false)
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.first?.state, .failed)
        XCTAssertEqual(transfer.saveRequests.first?.completed, [entries[0].trackSaveIdentity])
        try saveHostFixture(entries, in: store)
        try cache(entries[1], transfer: transfer, number: 2)
        await transfer.requestSave(Array(entries.prefix(2)).map(\.track), scope: "album:fixture")
        try await settled(transfer)
        XCTAssertEqual(transfer.saveRequests.first?.state, .complete)
        XCTAssertTrue(store.hasFile(entries[0]))
        XCTAssertTrue(store.hasFile(entries[1]))
    }

    func testRemovalReclaimsManagedAndCachedAudioWithoutDeletingCatalogOrOriginal() async throws {
        let (store, entries) = try fixture()
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        let original = root.appendingPathComponent("original.wav")
        try Data(repeating: 1, count: 1024).write(to: original)
        try cache(entries[0], transfer: library.transfer, number: 1)
        await library.transfer.requestSave([entries[0].track], scope: "track:track-1")
        try await settled(library.transfer)
        XCTAssertEqual(library.saveRequest(for: [entries[0].track], scope: "track:track-1")?.state, .complete)
        await library.inventoryTask?.value
        XCTAssertTrue(library.canRemoveLocalCopy(entries[0].track))
        library.removeLocalCopies([entries[0].track])
        XCTAssertFalse(store.hasFile(entries[0]))
        XCTAssertFalse(library.transfer.playbackCache.store.hasFile(entries[0]))
        XCTAssertEqual(try Data(contentsOf: original), Data(repeating: 1, count: 1024))
        XCTAssertEqual(try store.load()?.entries.count, 3)
        XCTAssertEqual(library.transfer.saveRequests.first?.state, .cancelled)
        library.closeLibrary()
    }

    func testRemovalKeepsConfirmedTargetAfterAlertDismissalClearsPendingTracks() async throws {
        let (store, entries) = try fixture()
        let library = makeLibrary(localStore: store)
        await library.openSavedLocalLibrary()
        await library.inventoryTask?.value
        for index in 0..<2 {
            try cache(entries[index], transfer: library.transfer, number: UInt8(index + 1))
            await library.transfer.requestSave([entries[index].track], scope: "track:" + entries[index].track.id)
            try await settled(library.transfer)
            await library.inventoryTask?.value
            XCTAssertTrue(library.canRemoveLocalCopy(entries[index].track))
        }

        library.localCopiesToRemove = [entries[0].track]
        let confirmedTracks = library.localCopiesToRemove
        // SwiftUI can dismiss the alert before invoking its destructive action.
        library.localCopiesToRemove = []
        library.removeLocalCopies(confirmedTracks)
        await library.inventoryTask?.value

        XCTAssertNil(library.message)
        XCTAssertFalse(store.hasFile(entries[0]))
        XCTAssertFalse(library.transfer.playbackCache.store.hasFile(entries[0]))
        XCTAssertFalse(library.hasManagedCopy(entries[0].track))
        XCTAssertEqual(library.saveRequest(for: [entries[0].track], scope: "track:track-1")?.state, .cancelled)
        XCTAssertTrue(store.hasFile(entries[1]))
        XCTAssertTrue(library.hasManagedCopy(entries[1].track))
        XCTAssertEqual(library.saveRequest(for: [entries[1].track], scope: "track:track-2")?.state, .complete)
        XCTAssertEqual(try store.load()?.entries.map(\.track.id), entries.map(\.track.id))
    }
}

/// Holds a value that a `@Sendable` test hook writes from the storage queue and the test reads afterwards.
private final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
