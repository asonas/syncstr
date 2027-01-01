import Foundation
import SwiftUI

struct OfflineSaveRequest: Codable, Identifiable {
    enum State: String, Codable { case waiting, wifi, saving, failed, cancelled, complete }
    var id: String
    var library: String
    var entries: [LocalEntry]
    var completed: Set<String> = []
    /// `failed` is written only when a pass has ended with nothing waiting and `trackFailures` is not empty.
    var state: State = .waiting
    /// Tracks whose stored rows were unreadable when the save was asked for. Their content is unknown
    /// until the catalog is read again. One that failed stays here with its message in `trackFailures`,
    /// so a retry can ask for it again even when the displayed list no longer shows it.
    var unresolved: [Track] = []
    /// A save the person asked for, which may use cellular data. It stays manual across retries.
    var manual = false
    /// Why each track that cannot be saved failed, by track ID. They are not tried again in this request.
    var trackFailures: [String: String] = [:]

    var isPending: Bool { [.waiting, .wifi, .saving].contains(state) }
    var trackCount: Int {
        entries.count + unresolved.count + trackFailures.keys.filter { id in
            !entries.contains { $0.track.id == id } && !unresolved.contains { $0.id == id }
        }.count
    }

    init(id: String, library: String, entries: [LocalEntry], completed: Set<String> = [], state: State = .waiting,
         unresolved: [Track] = [], manual: Bool = false, trackFailures: [String: String] = [:]) {
        self.id = id
        self.library = library
        self.entries = entries
        self.completed = completed
        self.state = state
        self.unresolved = unresolved
        self.manual = manual
        self.trackFailures = trackFailures
    }

    private enum CodingKeys: String, CodingKey { case id, library, entries, completed, state, unresolved, manual, trackFailures }
    /// Written until failures were kept per track: one message for the request and the IDs that failed.
    private enum EarlierKeys: String, CodingKey { case error, failedTracks }
    /// The failure of a track whose cause is not known. The menus show the same words as the failed state.
    static var unexplainedFailure: String { String(localized: "Couldn't save", comment: "Save failure with no known cause.") }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        library = try container.decode(String.self, forKey: .library)
        entries = try container.decode([LocalEntry].self, forKey: .entries)
        completed = try container.decode(Set<String>.self, forKey: .completed)
        state = try container.decode(State.self, forKey: .state)
        unresolved = try container.decodeIfPresent([Track].self, forKey: .unresolved) ?? []
        manual = try container.decodeIfPresent(Bool.self, forKey: .manual) ?? false
        if let failures = try container.decodeIfPresent([String: String].self, forKey: .trackFailures) {
            trackFailures = failures
        } else {
            let earlier = try decoder.container(keyedBy: EarlierKeys.self)
            var failed = try earlier.decodeIfPresent(Set<String>.self, forKey: .failedTracks) ?? []
            // A failed request from before the IDs were kept does not say which track failed.
            if failed.isEmpty, state == .failed {
                failed = Set(entries.filter { !completed.contains($0.trackSaveIdentity) && !completed.contains($0.saveIdentity) }.map(\.track.id))
                    .union(unresolved.map(\.id))
            }
            // The one message belonged to whichever track failed last. With several failed tracks it cannot be
            // matched to one of them, so they get a message that names no cause.
            let error = failed.count == 1 ? try earlier.decodeIfPresent(String.self, forKey: .error) : nil
            trackFailures = Dictionary(uniqueKeysWithValues: failed.map { ($0, error ?? Self.unexplainedFailure) })
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(library, forKey: .library)
        try container.encode(entries, forKey: .entries)
        try container.encode(completed, forKey: .completed)
        try container.encode(state, forKey: .state)
        try container.encode(unresolved, forKey: .unresolved)
        try container.encode(manual, forKey: .manual)
        try container.encode(trackFailures, forKey: .trackFailures)
    }
}

extension Library {
    var showsOfflineSaveControls: Bool { localCatalog != nil }

    func saveRequest(for tracks: [Track], scope: String) -> OfflineSaveRequest? {
        guard let catalog = localCatalog else { return nil }
        let own = transfer.saveRequests.first { $0.library == catalog.id && $0.id == scope }
        if let own, own.isPending || own.state == .failed { return own }
        // Only a track's own entry point looks at other requests. An album or a playlist of one track would take
        // another request's failure for its own, and its retry would start a save under the album's scope.
        guard tracks.count == 1, let track = tracks.first, scope == "track:" + track.id else { return own }
        // A request of another scope, such as the album, describes this track only by the track's own state
        // and its own failure. The failure comes first: it shows whether or not the track still has a copy,
        // and whatever an earlier request of the track's own scope ended as.
        let others = transfer.saveRequests.filter { $0.library == catalog.id && $0.state != .complete && $0.state != .cancelled }
        if var failed = others.last(where: { $0.trackFailures[track.id] != nil }) {
            failed.state = .failed
            failed.trackFailures = failed.trackFailures.filter { $0.key == track.id }
            return failed
        }
        // A save that is waiting for the track comes before the track's own ended request, such as the one a
        // retry of the album took the track from: the menu shows and cancels the save that is running.
        if !hasManagedCopy(track), var pending = others.last(where: { request in
            request.isPending && (request.entries.contains { $0.track.id == track.id } || request.unresolved.contains { $0.id == track.id })
        }) {
            pending.trackFailures = [:]
            return pending
        }
        return own
    }

    /// A pending or failed save of this scope comes first: it can hold tracks that the displayed catalog lacks,
    /// so the shown tracks alone would look saved.
    func saveProgress(for tracks: [Track], scope: String) -> SaveProgress {
        let request = saveRequest(for: tracks, scope: scope)
        let pending = request?.isPending ?? false
        let failures = failedSaves(for: tracks, scope: scope).count
        // Failures other requests hold make the save one to retry, but leave a pending one pending.
        let failed = request?.state == .failed || (!pending && failures > 0)
        var total = tracks.count
        // Only a request of this scope that is pending or failed adds its own tracks. One that ended, beside a
        // failure another request holds, says nothing about what a retry would save.
        if let request, request.id == scope, pending || request.state == .failed { total = max(total, request.trackCount) }
        return SaveProgress(saved: tracks.filter(hasManagedCopy).count, total: total, pending: pending, failed: failed,
                            failedTracks: failures)
    }

    /// The tracks a save of this scope counts as failed, each once. A track's own entry point counts what its
    /// menu shows. An album or a playlist counts the failures of its own request, which can name tracks the
    /// displayed list lacks, and the displayed tracks that failed in any other request of the library, such as
    /// one retried from its own menu.
    func failedSaves(for tracks: [Track], scope: String) -> Set<String> {
        guard let catalog = localCatalog else { return [] }
        if tracks.count == 1, let track = tracks.first, scope == "track:" + track.id {
            return Set(saveRequest(for: tracks, scope: scope)?.trackFailures.keys.map { $0 } ?? [])
        }
        let shown = Set(tracks.map(\.id))
        var failed = Set<String>()
        for request in transfer.saveRequests where request.library == catalog.id && request.state != .cancelled {
            failed.formUnion(request.id == scope ? Set(request.trackFailures.keys) : shown.intersection(request.trackFailures.keys))
        }
        return failed
    }
}

struct SaveProgress: Equatable {
    var saved: Int
    var total: Int
    var pending: Bool
    var failed = false
    /// How many tracks failed, wherever the failure is held.
    var failedTracks = 0
    var allSaved: Bool { !pending && !failed && total > 0 && saved == total }
    /// Whether saving can be asked for. A failed request can always be retried: its tracks may still have the
    /// copies of an earlier save, so the saved count alone would hide the retry.
    var offersSave: Bool { !pending && (failed || saved < total) }
}

extension LocalEntry {
    var trackSaveIdentity: String { track.id + ":" + sha256 }
    var saveIdentity: String { sha256 }
}

extension LocalTransfer {
    func requestSave(_ tracks: [Track], scope: String) async {
        guard !Task.isCancelled else { return }
        let ids = Set(tracks.map(\.id))
        if let pending = preparingSaves[scope] {
            if pending.tracks == ids, !pending.task.isCancelled { return }
            pending.task.cancel()
        }
        let token = UUID()
        let store = store
        let preparation = Task { try await store.snapshotInBackground() }
        preparingSaves[scope] = (token, ids, preparation)
        defer { if preparingSaves[scope]?.token == token { preparingSaves.removeValue(forKey: scope) } }
        do {
            let snapshot = try await withTaskCancellationHandler {
                try await preparation.value
            } onCancel: {
                preparation.cancel()
            }
            guard let snapshot else { throw LocalMusicError.invalidData }
            let catalog = snapshot.catalog
            try Task.checkCancellation()
            guard preparingSaves[scope]?.token == token else { return }
            // A save asked for while everything is being removed is queued after the removal,
            // and reads the earlier request only once the removal has emptied it.
            if let removal = removingAllSaves {
                onSaveWaitingForRemoval?()
                _ = await removal.result
                try Task.checkCancellation()
                guard preparingSaves[scope]?.token == token else { return }
            }
            let byID = Dictionary(catalog.entries.map { ($0.track.id, $0) }, uniquingKeysWith: { first, _ in first })
            // A retry carries the tracks of the earlier request, including ones the displayed list no longer shows.
            let previous = saveRequests.first { $0.library == catalog.id && $0.id == scope && $0.state != .cancelled && $0.state != .complete }
            var wanted = tracks
            // A track the catalog no longer has stays failed, with the message it failed with.
            var failures: [String: String] = [:]
            if let previous {
                wanted += previous.entries.map(\.track) + previous.unresolved
                let known = Set(wanted.map(\.id))
                for (id, message) in previous.trackFailures where !known.contains(id) {
                    if let entry = byID[id] { wanted.append(entry.track) } else { failures[id] = message }
                }
            }
            var entries: [LocalEntry] = []
            var unresolved: [Track] = []
            var seen = Set<String>()
            for track in wanted where seen.insert(track.id).inserted {
                if let entry = byID[track.id] { entries.append(entry) }
                // A missing track may be an unreadable row, so it waits for the catalog to be read again.
                else if snapshot.mayHold(track.id) { unresolved.append(track) }
                else if let previous {
                    failures[track.id] = previous.trackFailures[track.id] ?? LocalMusicError.invalidData.localizedDescription
                }
                else { throw LocalMusicError.invalidData }
            }
            guard !entries.isEmpty || !unresolved.isEmpty else { throw LocalMusicError.invalidData }
            // Asking again gives every track that waits for a repair another one at once, even after the host
            // sent it unusable. That includes the tracks carried over from the earlier request.
            if !unresolved.isEmpty {
                unrepairableIDs.subtract(unresolved.map(\.id))
                hostCatalogRejected = false
                resetCatalogRepairInterval()
            }
            stopSaveWorker()
            var updated = saveRequests.filter { $0.library != catalog.id || $0.id != scope }
            let request = OfflineSaveRequest(id: scope, library: catalog.id, entries: entries, unresolved: unresolved,
                                             manual: true, trackFailures: failures)
            // The tracks tried again are this request's now. They leave every other request they had failed in,
            // such as the album, the way a removed track does. Left in, the album would show a failure the retry
            // settles, or save the track itself with what it remembers of it, even after this request is cancelled.
            Self.release(Set(entries.map(\.track.id)).union(unresolved.map(\.id)), from: &updated, library: catalog.id, except: scope)
            updated.append(request)
            do { try persistSaves(updated) }
            catch {
                // The worker and its retry were stopped for this write, so the saves already in the queue start again.
                resumeSaves()
                throw error
            }
            resumeSaves(explicit: scope)
        } catch is CancellationError {
            return
        } catch {
            if preparingSaves[scope]?.token == token { status = error.localizedDescription }
        }
    }

    /// Takes these tracks out of the other requests of the library in which they have a failure: the failure,
    /// the entry and the unresolved record, as a removed track leaves a request. A request that only waits for
    /// a track, without a failure for it, is not touched.
    nonisolated static func release(_ ids: Set<String>, from requests: inout [OfflineSaveRequest], library: String, except scope: String) {
        for index in requests.indices where requests[index].library == library && requests[index].id != scope {
            let moved = ids.intersection(requests[index].trackFailures.keys)
            if moved.isEmpty { continue }
            let remaining = requests[index].entries.filter { !moved.contains($0.track.id) }
            requests[index].unresolved.removeAll { moved.contains($0.id) }
            requests[index].trackFailures = requests[index].trackFailures.filter { !moved.contains($0.key) }
            if remaining.isEmpty && requests[index].unresolved.isEmpty && requests[index].trackFailures.isEmpty {
                requests[index].state = .cancelled
            } else {
                requests[index].entries = remaining
                requests[index].completed.formIntersection(remaining.map(\.trackSaveIdentity))
                if requests[index].state == .failed, requests[index].trackFailures.isEmpty {
                    let completed = requests[index].completed
                    requests[index].state = requests[index].unresolved.isEmpty
                        && remaining.allSatisfy({ completed.contains($0.trackSaveIdentity) }) ? .complete : .waiting
                }
            }
        }
    }

    func cancelSavePreparations() {
        for preparation in preparingSaves.values { preparation.task.cancel() }
        preparingSaves.removeAll()
    }

    func cancelSave(_ request: OfflineSaveRequest) {
        var updated = saveRequests
        guard let index = updated.firstIndex(where: { $0.id == request.id && $0.library == request.library }) else { return }
        updated[index].state = .cancelled
        do {
            try persistSaves(updated)
            preparingSaves.removeValue(forKey: request.id)?.task.cancel()
            stopSaveWorker()
            resumeSaves()
        } catch { status = error.localizedDescription }
    }

    func cancelSaves(containing tracks: [Track]) throws {
        let ids = Set(tracks.map(\.id))
        var updated = saveRequests
        for index in updated.indices where updated[index].entries.contains(where: { ids.contains($0.track.id) })
            || updated[index].unresolved.contains(where: { ids.contains($0.id) })
            || updated[index].trackFailures.keys.contains(where: ids.contains) {
            if let library = hostConnection?.library ?? retainedHostLibrary, updated[index].library != library { continue }
            let remaining = updated[index].entries.filter { !ids.contains($0.track.id) }
            updated[index].unresolved.removeAll { ids.contains($0.id) }
            // A removed track no longer counts as failed, so its message goes with it and a later retry of the
            // album does not bring the track back.
            for id in ids { updated[index].trackFailures[id] = nil }
            if remaining.isEmpty && updated[index].unresolved.isEmpty && updated[index].trackFailures.isEmpty {
                updated[index].state = .cancelled
            } else {
                updated[index].entries = remaining
                updated[index].completed.formIntersection(remaining.map { usesHostCatalog ? $0.trackSaveIdentity : $0.saveIdentity })
                if updated[index].state == .failed, updated[index].trackFailures.isEmpty {
                    // Nothing failed any more: the request is complete, unless something is left that the worker has to look at.
                    updated[index].state = updated[index].unresolved.isEmpty
                        && remaining.allSatisfy({ updated[index].completed.contains(usesHostCatalog ? $0.trackSaveIdentity : $0.saveIdentity) })
                        ? .complete : .waiting
                }
            }
        }
        try persistSaves(updated)
        for (scope, preparation) in preparingSaves where !preparation.tracks.isDisjoint(with: ids) {
            preparation.task.cancel()
            preparingSaves.removeValue(forKey: scope)
        }
        stopSaveWorker()
    }

    func restoreSaves() {
        do {
            // Written only by an earlier build of this change; the queue now holds everything.
            try? FileManager.default.removeItem(at: store.root.appendingPathComponent("offline-saves-unresolved.json"))
            let url = store.root.appendingPathComponent("offline-saves.json")
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            // A queue that cannot be decoded throws before anything is written, so the file is kept as it is.
            var restored = try JSONDecoder().decode([OfflineSaveRequest].self, from: Data(contentsOf: url))
            for index in restored.indices {
                let entries = restored[index].entries.filter(LocalMusicStore.valid)
                if entries.count != restored[index].entries.count {
                    for dropped in restored[index].entries where !LocalMusicStore.valid(dropped) {
                        restored[index].trackFailures[dropped.track.id] = nil
                    }
                    restored[index].entries = entries
                    restored[index].completed.formIntersection(entries.flatMap { [$0.saveIdentity, $0.trackSaveIdentity] })
                }
                // A failed request with no failure left, for example when the failure came from a dropped entry,
                // has nothing to show or retry, so the worker checks the rest again.
                if restored[index].state == .saving || (restored[index].state == .failed && restored[index].trackFailures.isEmpty) {
                    restored[index].state = .waiting
                }
            }
            restored.removeAll { $0.entries.isEmpty && $0.unresolved.isEmpty && $0.trackFailures.isEmpty }
            try persistSaves(restored)
        } catch { status = String(localized: "Couldn't load the pending saves. \(error.localizedDescription)") }
    }

    private func persistSaves(_ requests: [OfflineSaveRequest]) throws {
        try store.prepare()
        try JSONEncoder().encode(requests).write(to: store.root.appendingPathComponent("offline-saves.json"), options: .atomic)
        saveRequests = requests
    }

    func stopSaveWorker() {
        saveGeneration = UUID()
        if let worker = saveWorker {
            worker.cancel()
            let id = UUID()
            stoppingSaveWorkers[id] = worker
            Task { [weak self] in
                await worker.value
                self?.stoppingSaveWorkers[id] = nil
            }
        }
        saveWorker = nil
        saveRetry?.cancel()
        saveRetry = nil
        saveSource?.stop()
        saveSource = nil
    }

    /// Waits until every stopped worker has ended, including ones stopped before this call.
    func waitForStoppedSaveWorkers() async {
        while let worker = stoppingSaveWorkers.values.first { await worker.value; await Task.yield() }
    }

    func setSavesBackgrounded(_ backgrounded: Bool) {
        savesBackgrounded = backgrounded
        if backgrounded {
            stopSaveWorker()
        } else { resumeSaves() }
    }

    private var savesCanStart: Bool {
        !retainsHostCatalog && !savesBackgrounded && removingAllSaves == nil && saveWorker == nil
            && saveRequests.contains(where: { (hostConnection == nil || $0.library == hostConnection?.library) && $0.isPending })
    }

    /// Starts the worker again after the retry interval, or once the host accepts audio requests again if that is later.
    private func scheduleSaveRetry() {
        let deadline = hostConnection.flatMap { hostAudioGate.deadline(for: $0.address.origin) }
        let interval = saveRetryInterval
        let gate = hostAudioGate
        saveRetry = Task { [weak self] in
            let now = gate.now()
            let retryAt = max(now + interval, deadline ?? now)
            do { try await gate.sleepUntil(retryAt); try Task.checkCancellation() } catch { return }
            self?.saveRetry = nil
            self?.resumeSaves()
        }
    }

    /// Called when a host refresh ends. One the host answered may have changed what waiting saves wait for,
    /// so they start at once. One that failed changed nothing: starting at once would skip the retry interval
    /// on every failed refresh, so the saves keep the retry they have, or get one.
    func resumeSaves(afterRefreshAnswered answered: Bool) {
        if answered { return resumeSaves() }
        if savesCanStart && saveRetry == nil { scheduleSaveRetry() }
    }

    func resumeSaves(explicit: String? = nil) {
        guard savesCanStart else { return }
        saveRetry?.cancel()
        saveRetry = nil
        let token = saveGeneration
        saveWorker = Task { [weak self] in
            guard let self else { return }
            var snapshotReadFailed = false
            var processableLibrary: String?
            // A file placed with its pin just before the worker was stopped is saved, so the library still learns of it.
            var savedUnannounced = false
            defer {
                if savedUnannounced { onSaved?() }
                if saveGeneration == token {
                    saveWorker = nil
                    if saveRequests.contains(where: { (snapshotReadFailed || $0.library == processableLibrary) && $0.isPending }) {
                        scheduleSaveRetry()
                    }
                }
            }
            do {
                try Task.checkCancellation()
                guard saveGeneration == token else { return }
                guard let snapshot = try await store.snapshotInBackground(),
                      hostConnection?.library == snapshot.catalog.id else {
                    // The stored catalog is not this host's yet, for example between a switch's commit and its
                    // publishing, so this host's saves are tried again later instead of being left without a retry.
                    processableLibrary = hostConnection?.library
                    return
                }
                let catalog = snapshot.catalog
                try Task.checkCancellation()
                guard saveGeneration == token else { return }
                processableLibrary = catalog.id
                // A track the catalog lacks waits only while it may be one of the unreadable rows. A row the host's
                // catalog left unreadable is the host's, and so is every row while the host answers with a catalog
                // that cannot be used; their saves fail instead of waiting for a repair.
                let unrepairable = unrepairableIDs
                let rejected = hostCatalogRejected
                func waitsForRepair(_ id: String) -> Bool { snapshot.mayHold(id) && !rejected && !unrepairable.contains(id) }
                let repairable = rejected ? 0 : snapshot.unreadableIDs.subtracting(unrepairable).count + snapshot.unreadableWithoutID
                // The repair is recorded with the number of rows; a row whose key and payload disagree has two IDs.
                if repairable > 0 { requestCatalogRepair(snapshot.unreadableEntries, for: catalog.id) }
                let unusable = String(localized: "This song can't be saved because its details in the host library couldn't be read.")
                // A track that is saved has no failure left to show. Another request can still hold one, for example
                // an album that asked for audio the host has since replaced and failed earlier in this pass, so the
                // track leaves that request as it does on a retry. Requests are only changed in place, never removed,
                // and each is read again when the loop reaches it.
                @MainActor func queueAfterSaving(_ id: String, under scope: String) -> [OfflineSaveRequest] {
                    var queue = self.saveRequests
                    Self.release([id], from: &queue, library: catalog.id, except: scope)
                    return queue
                }
                let byID = Dictionary(catalog.entries.map { ($0.track.id, $0) }, uniquingKeysWith: { first, _ in first })
                for index in saveRequests.indices {
                    guard saveRequests[index].library == catalog.id, saveRequests[index].isPending else { continue }
                    try Task.checkCancellation()
                    let automatic = !saveRequests[index].manual && saveRequests[index].id != explicit
                    // `waiting` keeps the request pending; `holdDownloads` stops fetching for the rest of it.
                    // A track that waits for the catalog only sets `waiting`, so healthy tracks after it still download.
                    var waiting = false
                    var holdDownloads = false
                    var stillUnresolved: [Track] = []
                    for track in saveRequests[index].unresolved {
                        if saveRequests[index].trackFailures[track.id] != nil {
                            stillUnresolved.append(track)
                        } else if let entry = byID[track.id] {
                            if !saveRequests[index].entries.contains(where: { $0.track.id == track.id }) { saveRequests[index].entries.append(entry) }
                        } else if waitsForRepair(track.id) {
                            stillUnresolved.append(track)
                            waiting = true
                        } else {
                            stillUnresolved.append(track)
                            // It may be an unreadable row and still does not wait: the host has it unusable.
                            saveRequests[index].trackFailures[track.id] = snapshot.mayHold(track.id)
                                ? unusable : LocalMusicError.invalidData.localizedDescription
                        }
                    }
                    saveRequests[index].unresolved = stillUnresolved
                    let request = saveRequests[index]
                    for (position, requested) in request.entries.enumerated() {
                        var entry = requested
                        try Task.checkCancellation()
                        guard saveGeneration == token else { return }
                        if request.trackFailures[requested.track.id] != nil { continue }
                        saveRequests[index].completed.remove(entry.trackSaveIdentity)
                        do {
                            guard let current = byID[requested.track.id], current.sha256 == requested.sha256 else {
                                if byID[requested.track.id] == nil && waitsForRepair(requested.track.id) { waiting = true; continue }
                                if byID[requested.track.id] == nil && snapshot.mayHold(requested.track.id) {
                                    saveRequests[index].trackFailures[requested.track.id] = unusable
                                    continue
                                }
                                throw LocalMusicError.invalidData
                            }
                            if hostConnection != nil {
                                entry = current
                                saveRequests[index].entries[position] = current
                            }
                            let saved = try await CatalogStorage.shared.commitSavedFile { [files = store, entry, host = hostConnection != nil] in
                                let database = host ? try files.database() : nil
                                guard try files.verifiedFile(entry, host: host, inventory: database, requireHash: true) != nil else { return false }
                                try database?.saveAudioPin(entry)
                                return true
                            }
                            if saved && hostConnection != nil { savedUnannounced = true }
                            try Task.checkCancellation()
                            guard saveGeneration == token else { return }
                            if saved {
                                saveRequests[index].completed.insert(entry.trackSaveIdentity)
                                try persistSaves(queueAfterSaving(entry.track.id, under: request.id))
                                if hostConnection != nil { savedUnannounced = false; onSaved?() }
                                continue
                            }
                            let cached = try await playbackCache.fileInBackground(entry)
                            // Released on every exit from this entry, including cancellation just below.
                            defer { if let cached { playbackCache.release(cached) } }
                            try Task.checkCancellation()
                            guard saveGeneration == token else { return }
                            var savedFromCache = false
                            if let cached { savedFromCache = try await protectCachedFile(cached, entry: entry) }
                            if savedFromCache { savedUnannounced = true }
                            if !savedFromCache {
                                try Task.checkCancellation()
                                guard saveGeneration == token else { return }
                                if holdDownloads { continue }
                                if let host = hostConnection, let deadline = hostAudioGate.deadline(for: host.address.origin),
                                   hostAudioGate.now() < deadline {
                                    waiting = true
                                    holdDownloads = true
                                    continue
                                }
                                if automatic && !permitsAutomaticSaveAudio {
                                    saveRequests[index].state = savePathIsCellular ? .wifi : .waiting
                                    waiting = true
                                    holdDownloads = true
                                    continue
                                }
                                saveRequests[index].state = .saving
                                try persistSaves(saveRequests)
                                if let source = makeLibrarySource() {
                                    saveSource = source
                                    defer { source.stop(); if saveGeneration == token { saveSource = nil } }
                                    try await source.download(entry, cache: nil, diagnostic: nil) { _ in }
                                    savedUnannounced = true
                                } else {
                                    waiting = true
                                    holdDownloads = true
                                    continue
                                }
                            }
                            try Task.checkCancellation()
                            guard saveGeneration == token else { return }
                            saveRequests[index].completed.insert(entry.trackSaveIdentity)
                            try persistSaves(queueAfterSaving(entry.track.id, under: request.id))
                            savedUnannounced = false
                            onSaved?()
                        } catch {
                            try Task.checkCancellation()
                            guard saveGeneration == token else { return }
                            if hostConnection != nil, error is URLError { waiting = true; holdDownloads = true }
                            else if case HostAPIError.rateLimited = error { waiting = true; holdDownloads = true }
                            else if case LocalMusicError.disconnected = error { waiting = true; holdDownloads = true }
                            else {
                                // A track that cannot be saved is not tried again in this request, so a request
                                // still waiting for other tracks does not repeat a download that fails.
                                saveRequests[index].trackFailures[requested.track.id] = (error as? CocoaError)?.code == .fileWriteOutOfSpace
                                    ? String(localized: "This device doesn't have enough free space to save this song. Free up space and try again.")
                                    : error.localizedDescription
                            }
                        }
                    }
                    guard saveGeneration == token else { return }
                    // A track that failed, including one still missing from a whole catalog, keeps the request from completing.
                    let finished = saveRequests[index].unresolved.isEmpty && saveRequests[index].trackFailures.isEmpty
                        && saveRequests[index].entries.allSatisfy { self.saveRequests[index].completed.contains($0.trackSaveIdentity) }
                    // A request fails only when no track can still progress and some track failed.
                    saveRequests[index].state = finished ? .complete
                        : waiting || saveRequests[index].trackFailures.isEmpty ? (saveRequests[index].state == .wifi ? .wifi : .waiting) : .failed
                    try persistSaves(saveRequests)
                }
            } catch is CancellationError {
                // A file placed in the saved folder already has its pin, so nothing is left to protect.
            } catch {
                snapshotReadFailed = processableLibrary == nil
                if saveGeneration == token { status = String(localized: "Couldn't update the pending saves. \(error.localizedDescription)") }
            }
        }
    }

    private func protectCachedFile(_ url: URL, entry: LocalEntry) async throws -> Bool {
        try await CatalogStorage.shared.commitSavedFile { [store, host = hostConnection != nil] in
            try store.importCachedFile(url, entry: entry, host: host, pin: host)
        }
    }
}

struct SavedAudioSummary: Equatable, Sendable {
    var pins: Set<SavedAudioPin> = []
    var bytes: Int64 = 0
    /// Audio in the saved folder that no pin names, such as a file whose removal failed.
    var unpinnedFiles = 0
}

extension LocalMusicStore {
    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "alac", "audio"]

    /// A stored audio file is named by its content hash and an audio extension.
    static func isAudioFileName(_ url: URL) -> Bool {
        audioExtensions.contains(url.pathExtension) && SHA256Hex.isValid(url.deletingPathExtension().lastPathComponent)
    }

    /// Every audio file in the folder by hash, or only those of `hashes`. A missing folder holds no files;
    /// any other listing failure throws, so a caller never mistakes an unreadable folder for an empty one.
    func audioFiles(for hashes: Set<String>? = nil) throws -> [String: [URL]] {
        if hashes?.isEmpty == true { return [:] }
        let urls: [URL]
        do { urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) }
        catch CocoaError.fileReadNoSuchFile { return [:] }
        catch CocoaError.fileNoSuchFile { return [:] }
        var files: [String: [URL]] = [:]
        for url in urls where Self.isAudioFileName(url) {
            let hash = url.deletingPathExtension().lastPathComponent
            guard hashes?.contains(hash) ?? true,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            files[hash, default: []].append(url)
        }
        return files
    }

    func savedAudioSummary() throws -> SavedAudioSummary {
        let pins = try database().savedAudioPinList()
        let pinned = Set(pins.map(\.hash))
        let all = try audioFiles()
        let bytes = all.values.joined().reduce(Int64(0)) { total, url in
            total + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return SavedAudioSummary(pins: pins, bytes: bytes, unpinnedFiles: all.keys.filter { !pinned.contains($0) }.count)
    }
}

extension LocalTransfer {
    /// The audio whose files go when these pins are removed: no other pin and no save in the queue still holds it.
    nonisolated static func unusedAudio(removing pins: Set<SavedAudioPin>, keeping requested: Set<String>,
                                        database: CatalogDatabase) throws -> Set<String> {
        let held = Set(try database.savedAudioPinList().subtracting(pins).map(\.hash)).union(requested)
        return Set(pins.map(\.hash)).subtracting(held)
    }

    /// The audio that removing these entries' saved copies would delete, once their requests are cancelled.
    func audioRemoved(with entries: [LocalEntry]) throws -> Set<String> {
        try Self.unusedAudio(removing: Set(entries.map { SavedAudioPin(track: $0.track.id, hash: $0.sha256) }),
                             keeping: requestedAudio, database: store.database())
    }

    /// Removes the files before the pins. A pin whose file could not be removed stays, so the saved music
    /// keeps showing as saved and a later removal can try again. Returns those pins.
    nonisolated static func discard(_ pins: Set<SavedAudioPin>, keeping requested: Set<String>, store: LocalMusicStore,
                                    cache: LocalMusicStore, protected: Set<String>, database: CatalogDatabase) throws -> Set<SavedAudioPin> {
        let unused = try unusedAudio(removing: pins, keeping: requested, database: database)
        var failed = Set<String>()
        for (hash, urls) in try store.audioFiles(for: unused).merging(try cache.audioFiles(for: unused), uniquingKeysWith: +) {
            for url in urls where !protected.contains(url.resolvingSymlinksInPath().path) {
                do { try FileManager.default.removeItem(at: url) }
                catch CocoaError.fileNoSuchFile {}
                catch { failed.insert(hash) }
            }
        }
        let kept = pins.filter { failed.contains($0.hash) }
        _ = try database.removeAudioPins(pins.subtracting(kept))
        for hash in unused.subtracting(failed) { try database.forgetAudio(hash: hash) }
        return kept
    }

    /// Removes every saved audio file in the saved folder, then the pins of the files that are gone.
    /// Returns the hashes whose files stayed. The playback cache and artwork are not touched.
    nonisolated static func discardAll(store: LocalMusicStore, protected: Set<String>, database: CatalogDatabase) throws -> Set<String> {
        let files = try store.audioFiles()
        var failed = Set<String>()
        for (hash, urls) in files {
            for url in urls {
                if protected.contains(url.resolvingSymlinksInPath().path) { failed.insert(hash); continue }
                do { try store.removeFile(url) }
                catch CocoaError.fileNoSuchFile {}
                catch { failed.insert(hash) }
            }
        }
        try database.transaction {
            let removed = try database.savedAudioPinList().filter { !failed.contains($0.hash) }
            for pin in removed { try database.removeAudioPin(pin) }
            // A retry after a failed transaction finds the files already gone, so the pins and the records themselves
            // name what to forget too.
            let forgotten = Set(files.keys).union(removed.map(\.hash)).union(try database.recordedAudioHashes()).subtracting(failed)
            for hash in forgotten { try database.forgetAudio(hash: hash) }
        }
        return failed
    }

    /// Hashes that a save still in the queue can reuse.
    var requestedAudio: Set<String> {
        Set(saveRequests.filter { $0.state != .cancelled }.flatMap { $0.entries.map(\.sha256) })
    }

    func refreshSavedAudio() async {
        let files = store
        if let summary = try? await CatalogStorage.shared.perform({ try files.savedAudioSummary() }) { savedAudio = summary }
    }

    /// Removes every save on this device: the queue, the pins and the saved files.
    /// A second call while one runs waits for it, so no save can start between them.
    /// `beforeRemoving` runs once no save is running and before any file is removed.
    func removeAllSavedAudio(beforeRemoving: @escaping @MainActor () -> Void = {}) async throws {
        if let running = removingAllSaves { return try await running.value }
        let task = Task { @MainActor in try await self.discardAllSaves(beforeRemoving: beforeRemoving) }
        removingAllSaves = task
        let result = await task.result
        removingAllSaves = nil
        onSaved?()
        await refreshSavedAudio()
        resumeSaves()
        try result.get()
    }

    private func discardAllSaves(beforeRemoving: @MainActor () -> Void) async throws {
        cancelSavePreparations()
        stopSaveWorker()
        // Waiting for the workers themselves, not a flag: a worker stopped earlier, for example when the app went
        // to the background, may still be placing a file with its pin.
        await waitForStoppedSaveWorkers()
        beforeRemoving()
        // The queue ends every pending request before anything is removed, so a removal that stops halfway,
        // for example on a database error, never leaves a request that fetches the removed tracks again.
        let requests = saveRequests
        if requests.contains(where: \.isPending) {
            try persistSaves(requests.map { request in
                var request = request
                if request.isPending { request.state = .cancelled }
                return request
            })
        }
        let files = store
        let protected = playbackCache.protectedPaths
        let failed = try await CatalogStorage.shared.commit {
            try Self.discardAll(store: files, protected: protected, database: files.database())
        }
        // A request stays only for files that could not be removed, so they can be removed again later.
        let kept = requests.compactMap { request -> OfflineSaveRequest? in
            var request = request
            request.entries = request.entries.filter { failed.contains($0.sha256) }
            request.unresolved = []
            guard !request.entries.isEmpty else { return nil }
            request.completed.formIntersection(request.entries.map(\.trackSaveIdentity))
            // The failures of removed tracks go with them.
            let left = Set(request.entries.map(\.track.id))
            request.trackFailures = request.trackFailures.filter { left.contains($0.key) }
            // Kept only so the leftover files can be removed again; it must not start saving them.
            if request.isPending || request.state == .failed { request.state = request.trackFailures.isEmpty ? .complete : .failed }
            return request
        }
        // The queue file sits in the same folder; when nothing could be removed, writing it would fail the same way.
        let stateOf = { (requests: [OfflineSaveRequest]) in requests.map { [$0.state.rawValue] + $0.trackFailures.keys.sorted() } }
        if kept.map(\.entries) != saveRequests.map(\.entries) || saveRequests.contains(where: { !$0.unresolved.isEmpty })
            || stateOf(kept) != stateOf(saveRequests) {
            // Kept in memory even when the write fails, so the leftovers are not saved again in this session.
            do { try persistSaves(kept) } catch { saveRequests = kept; throw error }
        }
        if !failed.isEmpty { throw LocalMusicError.removalIncomplete }
    }
}

struct OfflineSaveControls: View {
    @ObservedObject var library: Library
    var tracks: [Track]
    var scope: String
    var compact = false
    var iconOnly = false

    private var request: OfflineSaveRequest? { library.saveRequest(for: tracks, scope: scope) }
    private var progress: SaveProgress { library.saveProgress(for: tracks, scope: scope) }
    private var saved: Int { progress.saved }
    private var pending: Bool { progress.pending }
    private var total: Int { progress.total }
    private var allSaved: Bool { progress.allSaved }
    private var removalPending: Bool { tracks.contains(where: library.isLocalCopyRemovalPending) }
    /// A track shows why it failed; an album or a playlist shows how many of its tracks failed.
    private var failure: String? {
        if compact { return tracks.first.flatMap { request?.trackFailures[$0.id] } }
        return progress.failedTracks > 0 ? String(localized: "\(progress.failedTracks) tracks couldn't be saved") : nil
    }
    private var failed: Bool { progress.failed }
    private var saveActionTitle: String {
        failed ? String(localized: "Retry Saving") : String(localized: "Save to This Device")
    }
    private var cancelSaveTitle: String {
        compact && (request?.trackCount ?? 0) > 1 ? String(localized: "Cancel Album Save") : String(localized: "Cancel Saving")
    }
    private var couldNotSave: String { String(localized: "Couldn't save", comment: "Save failure with no known cause.") }
    private var savedCountText: String { String(localized: "\(saved) of \(total) saved") }

    var body: some View {
#if os(macOS)
        if iconOnly && !removalPending && progress.offersSave {
            Button {
                Task { await library.transfer.requestSave(tracks, scope: scope) }
            } label: {
                Image(failed ? "regen-circle-alert" : "regen-cloud-download")
                    .resizable().renderingMode(.template).scaledToFit().frame(width: 20, height: 20)
                    .frame(width: 36, height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(saveActionTitle)
            .accessibilityValue(saveStatus)
            .syncstrHelp(saveActionTitle + " · " + saveStatus)
            .contextMenu {
                Text(saveStatus)
                if tracks.contains(where: library.canRemoveLocalCopy) {
                    Button("Remove from This Device", role: .destructive) { library.localCopiesToRemove = tracks }
                }
            }
        } else {
            saveControls
        }
#else
        saveControls
#endif
    }

    @ViewBuilder private var saveControls: some View {
        if compact || iconOnly {
            Menu {
                Text(saveStatus)
                if !removalPending {
                    if let failure, failure != saveStatus { Text(failure) }
                    if pending, let request {
                        Button(request.trackCount > tracks.count ? String(localized: "Cancel Saving the Whole Album") : String(localized: "Cancel Saving")) {
                            library.transfer.cancelSave(request)
                        }
                    } else if progress.offersSave {
                        Button(saveActionTitle) {
                            Task { await library.transfer.requestSave(tracks, scope: scope) }
                        }
                    }
                    if !pending && tracks.contains(where: library.canRemoveLocalCopy) {
                        Button("Remove from This Device", role: .destructive) { library.localCopiesToRemove = tracks }
                    }
                }
            } label: {
                Group {
                    if removalPending || (pending && saved < total) {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(allSaved ? "regen-circle-check" : failed ? "regen-circle-alert" : compact ? "regen-dots" : "regen-cloud-download")
                            .resizable().renderingMode(.template).scaledToFit().frame(width: 20, height: 20)
                    }
                }
#if os(iOS)
                .frame(width: 44, height: 44)
#else
                .frame(width: 36, height: 36)
#endif
                .contentShape(Rectangle())
            }
#if os(macOS)
            // A borderless menu draws its icon in black, which dark mode hides.
            .menuStyle(.button).buttonStyle(.plain)
#else
            .menuStyle(.borderlessButton)
#endif
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(compact ? String(localized: "Save options for \(tracks.first?.title ?? "")") : String(localized: "Album save options"))
            .accessibilityValue(saveStatus)
#if os(macOS)
            .syncstrHelp(saveStatus)
#else
            .help(saveStatus)
#endif
        } else {
        VStack(alignment: .leading, spacing: 4) {
            if removalPending {
                Text("Waiting to Remove").font(.caption).foregroundStyle(.secondary)
            } else if pending, let request {
                Text(request.state == .wifi ? String(localized: "Waiting for Wi-Fi") : request.state == .saving ? String(localized: "Saving") : String(localized: "Waiting for Connection"))
                    .font(.caption).foregroundStyle(.secondary)
                if !compact { Text(savedCountText).font(.caption).monospacedDigit() }
                Button(cancelSaveTitle) { library.transfer.cancelSave(request) }
                if !compact, let failure { Text(failure).font(.caption).foregroundStyle(.secondary) }
            } else if allSaved {
                Text(compact ? String(localized: "Saved") : String(localized: "\(saved) tracks saved")).font(.caption).foregroundStyle(.secondary)
            } else {
                if saved > 0 { Text(savedCountText).font(.caption) }
                if failed {
                    Text(compact ? couldNotSave : failure ?? couldNotSave).font(.caption).foregroundStyle(.secondary)
#if os(macOS)
                        .syncstrHelp(failure ?? couldNotSave)
#else
                        .help(failure ?? couldNotSave)
#endif
                }
                Button {
                    Task { await library.transfer.requestSave(tracks, scope: scope) }
                } label: {
                    if iconOnly {
                        Image("regen-cloud-download").resizable().renderingMode(.template)
                            .scaledToFit().frame(width: 20, height: 20)
#if os(iOS)
                            .frame(minWidth: 44, minHeight: 44)
#else
                            .frame(width: 32, height: 32)
#endif
                    } else {
                        Text(failed ? String(localized: "Retry Saving") : compact ? String(localized: "Save", comment: "Short button title.") : String(localized: "Save to This Device"))
                    }
                }
                .accessibilityLabel(saveActionTitle)
#if os(macOS)
                .syncstrHelp(saveActionTitle)
#else
                .help(saveActionTitle)
#endif
            }
            if !compact && tracks.contains(where: library.canRemoveLocalCopy) && !pending && !removalPending {
                Button("Remove from This Device", role: .destructive) { library.localCopiesToRemove = tracks }
            }
        }
        .frame(maxWidth: compact ? 120 : nil, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(compact ? String(localized: "Save status for \(tracks.first?.title ?? "")") : String(localized: "Offline Save"))
        }
    }

    private var saveStatus: String {
        if removalPending { return String(localized: "Waiting to Remove") }
        if allSaved { return String(localized: "Saved") }
        if failed { return compact ? couldNotSave : failure ?? couldNotSave }
        switch request?.state {
        case .wifi: return String(localized: "Waiting for Wi-Fi")
        case .waiting: return String(localized: "Waiting for Connection")
        case .saving: return String(localized: "Saving · \(saved) of \(total) saved")
        default: return saved > 0 ? savedCountText : String(localized: "Not Saved")
        }
    }
}

struct OfflineSaveRemoval: ViewModifier {
    @ObservedObject var library: Library
    var enabled = true

    func body(content: Content) -> some View {
        content.alert("Remove Saved Copy from This Device?", isPresented: Binding(
            get: { enabled && !library.localCopiesToRemove.isEmpty },
            set: { if !$0 { library.localCopiesToRemove = [] } }
        ), presenting: library.localCopiesToRemove) { tracks in
            Button("Cancel", role: .cancel) {}
            Button("Remove Saved Copy", role: .destructive) {
                let libraryID = library.localCatalog?.id
                Task { @MainActor in
                    guard library.localCatalog?.id == libraryID else { return }
                    library.removeLocalCopies(tracks)
                }
            }
        } message: { tracks in
            Text("This deletes the managed copies of \(tracks.count) tracks. Playback of those tracks stops. The shared library, audio on other devices, and original files remain.")
        }
    }
}
