import AVFoundation
import Combine
import Foundation
import SQLite3
import XCTest
#if os(iOS)
@testable import Syncstr
#endif

private struct HostReply {
    var status = 200
    var headers: [String: String] = [:]
    var data = Data()
    var gate: HostResponseGate?
}

private final class EvictedPlaybackCache: PlaybackCache {
    override func fileInBackground(_ entry: LocalEntry, diagnostic: PlaybackDiagnosticContext? = nil) async throws -> URL? {
        let verified = try await super.fileInBackground(entry, diagnostic: diagnostic)
        let url = try XCTUnwrap(verified)
        try FileManager.default.removeItem(at: url)
        return url
    }
}

private final class PausedPlaybackCache: PlaybackCache {
    var beforeLookup: () async -> Void = {}

    override func fileInBackground(_ entry: LocalEntry, diagnostic: PlaybackDiagnosticContext? = nil) async throws -> URL? {
        await beforeLookup()
        return try await super.fileInBackground(entry, diagnostic: diagnostic)
    }
}

private final class CatalogRequestTags: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String?] = []

    var values: [String?] { lock.withLock { recorded } }
    func append(_ tag: String?) { lock.withLock { recorded.append(tag) } }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false

    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private final class HostResponseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [() -> Void] = []
    private var released = false
    let started: XCTestExpectation
    let cancelled: XCTestExpectation?
    let duplicate: XCTestExpectation?

    init(started: XCTestExpectation, cancelled: XCTestExpectation? = nil, duplicate: XCTestExpectation? = nil) {
        self.started = started
        self.cancelled = cancelled
        self.duplicate = duplicate
    }

    func hold(_ response: @escaping () -> Void) {
        let alreadyReleased = lock.withLock {
            if !responses.isEmpty || released { duplicate?.fulfill() }
            if !released { responses.append(response) }
            return released
        }
        started.fulfill()
        if alreadyReleased { response() }
    }

    func release() {
        let held = lock.withLock {
            released = true
            defer { responses.removeAll() }
            return responses
        }
        held.forEach { $0() }
    }
}

private final class HostProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> HostReply
    private static let lock = NSLock()
    private static var handlers: [String: Handler] = [:]

    static func register(_ handler: @escaping Handler) -> URLSessionConfiguration {
        let key = UUID().uuidString
        lock.withLock { handlers[key] = handler }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HostProtocol.self]
        config.httpAdditionalHeaders = ["X-Fixture": key]
        return config
    }

    static func unregister(_ configuration: URLSessionConfiguration) {
        guard let key = configuration.httpAdditionalHeaders?["X-Fixture"] as? String else { return }
        _ = lock.withLock { handlers.removeValue(forKey: key) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private var gate: HostResponseGate?
    override func startLoading() {
        do {
            let key = request.value(forHTTPHeaderField: "X-Fixture") ?? ""
            guard let handler = Self.lock.withLock({ Self.handlers[key] }), let url = request.url else { throw URLError(.badURL) }
            let reply = try handler(request)
            let http = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
            if (300..<400).contains(reply.status), let location = reply.headers["Location"], let target = URL(string: location) {
                var next = request
                next.url = target
                client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: http)
            }
            let finish = { [weak self] in
                guard let self else { return }
                client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: reply.data)
                client?.urlProtocolDidFinishLoading(self)
            }
            gate = reply.gate
            if let gate { gate.hold(finish) } else { finish() }
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { gate?.cancelled?.fulfill() }
}

@MainActor
final class HostAPITests: XCTestCase {
    private let audioSHA256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    private let libraryID = "2cda036e-e0e7-41c1-8cec-91bb91bc3ea1"
    private let node = "884b012a-9e94-4e12-b142-83601fe897e0"
    private var marker: String { "1.\(node).\(String(repeating: "a", count: 64))" }

    private func fixture(secondHash: String? = nil) throws -> (HostReply, String, Data) {
        let bundle = Bundle(for: Self.self)
        func object(_ name: String) throws -> [String: Any] {
            let file = try XCTUnwrap(bundle.url(forResource: name, withExtension: "json"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        }
        let images = try object("album-artwork")
        var organization = try XCTUnwrap(images["organization"] as? [String: Any])
        var member = try XCTUnwrap((organization["tracks"] as? [[String: Any]])?.first)
        member["sha256"] = audioSHA256
        var second = member
        second["id"] = "track-b"
        if let secondHash { second["sha256"] = secondHash }
        organization["tracks"] = [member, second]
        var artwork = try XCTUnwrap(organization["artwork"] as? [String: Any])
        let assets = try XCTUnwrap(artwork["assets"] as? [String: String])
        let blue = try XCTUnwrap(images["blue"] as? String)
        let jpeg = try XCTUnwrap(assets[blue].flatMap { Data(base64Encoded: $0) })
        artwork["assets"] = assets.mapValues { _ in "" }
        organization["artwork"] = artwork
        var entry = try object("local-entry")
        entry.removeValue(forKey: "artwork")
        entry["importedAlbum"] = ["title": "Collection", "compilationValues": ["1"]] as [String: Any]
        func track(_ id: String) throws -> [String: Any] {
            var result = entry
            var track = try XCTUnwrap(entry["track"] as? [String: Any])
            track["id"] = id
            track["coverArt"] = id
            track["albumId"] = "album-a"
            result["track"] = track
            if id == "track-b", let secondHash { result["sha256"] = secondHash }
            return result
        }
        let playlist: [String: Any] = ["id": "xml:list", "sourceLibrary": "xml", "sourcePlaylist": "list",
            "sourceFingerprint": audioSHA256, "name": "Fixture playlist", "kind": "manual", "definition": [:],
            "items": [["id": "item", "sourceTrack": "item", "title": "Fixture", "trackId": "track-a", "sha256": audioSHA256]]]
        let catalog: [String: Any] = ["id": libraryID, "name": "Fixture", "marker": marker, "organization": organization,
            "entries": try [track("track-a"), track("track-b")], "playlists": [playlist], "conflictedPlaylists": ["xml:list"], "extra": true]
        return try (HostReply(headers: ["ETag": "W/\"\(libraryID).\(marker)\""], data: JSONSerialization.data(withJSONObject: catalog)), blue, jpeg)
    }

    private func store() -> LocalMusicStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        removeStoreAfterTest(root)
        return LocalMusicStore(root: root)
    }

    private func configuration(_ handler: @escaping HostProtocol.Handler) -> URLSessionConfiguration {
        let config = HostProtocol.register(handler)
        addTeardownBlock { HostProtocol.unregister(config) }
        return config
    }

    private func hostInformation(_ address: HostAddress) -> HostLibraryInfo {
        let host = HostLibraryInfo.Host(id: node, address: address.origin.absoluteString)
        return HostLibraryInfo(library: libraryID, name: "Fixture", host: host, hosts: [host], role: "primary", marker: marker)
    }

    private func informationReply(library: String) throws -> HostReply {
        let host = ["id": node, "address": "https://advertised.example.test"]
        let object: [String: Any] = ["library": library, "name": "Remote", "host": host, "hosts": [host],
                                     "role": "primary", "marker": marker]
        return try HostReply(data: JSONSerialization.data(withJSONObject: object))
    }

#if os(macOS)
    func testMissingFolderOffersRecoveryAndDoesNotDiscardTheSelectedSource() async throws {
        let files = store()
        let library = makeLibrary(localStore: files)
        await library.restoreLibrary()
        XCTAssertFalse(library.connected)
        XCTAssertNil(library.folderSetup)
        let folder = files.root.appendingPathComponent("Collection")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "untagged", withExtension: "m4a"))
        try FileManager.default.copyItem(at: fixture, to: folder.appendingPathComponent("First.m4a"))
        await library.openMusicFolder(folder)?.value
        let bookmark = try XCTUnwrap(files.database().musicFolderBookmark())
        try FileManager.default.removeItem(at: folder)
        let relaunched = makeLibrary(localStore: files)
        await relaunched.restoreLibrary()
        XCTAssertFalse(relaunched.connected)
        XCTAssertFalse(relaunched.restoringSession)
        guard case .failure = relaunched.folderSetup else { return XCTFail("Expected a folder access error") }
        relaunched.cancelFolderSetup()
        await relaunched.restoreLibrary()
        XCTAssertNil(relaunched.folderSetup)
        XCTAssertEqual(try files.database().musicFolderBookmark(), bookmark)
    }

    func testFolderAndHostSwitchOnlyAfterSuccessfulSetup() async throws {
        let (catalog, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://music.example.test")
        let config = configuration { _ in catalog }
        let library = makeLibrary(localStore: files, hostConfiguration: config)
        let transfer = library.transfer
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let original = library.tracks
        let folder = files.root.appendingPathComponent("Collection")
        let album = folder.appendingPathComponent("Album")
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let broken = album.appendingPathComponent("broken.mp3")
        try Data([1, 2, 3]).write(to: broken)
        await library.openMusicFolder(folder)?.value
        guard case .empty("Collection") = library.folderSetup else { return XCTFail("Expected recovery actions") }
        XCTAssertEqual(library.tracks, original)
        XCTAssertEqual(try files.database().hostConnection()?.address, address)
        XCTAssertNil(try files.database().musicFolderBookmark())

        for suffix in ["mp3", "m4a", "flac"] {
            let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "untagged", withExtension: suffix))
            try FileManager.default.copyItem(at: fixture, to: album.appendingPathComponent("Track \(suffix).\(suffix)"))
        }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.mp3"),
                                                  withDestinationURL: album.appendingPathComponent("Track mp3.mp3"))
        let pending = library.openMusicFolder(folder)
        library.cancelFolderSetup()
        await pending?.value
        XCTAssertNil(library.folderSetup)
        XCTAssertEqual(library.tracks, original)
        XCTAssertNil(try files.database().musicFolderBookmark())

        await library.openMusicFolder(folder)?.value
        XCTAssertNil(library.folderSetup)
        XCTAssertNil(transfer.hostConnection)
        XCTAssertTrue(library.playlists.isEmpty)
        XCTAssertFalse(library.showsOfflineSaveControls)
        XCTAssertEqual(library.albums.map(\.title), ["Album"])
        XCTAssertEqual(library.tracks.map(\.title), ["Track flac", "Track m4a", "Track mp3"])
        XCTAssertTrue(library.tracks.allSatisfy { !library.canRemoveLocalCopy($0) })
        XCTAssertEqual(try files.database().retainedHostLibrary(), libraryID)
        _ = try XCTUnwrap(files.database().musicFolderBookmark())
        let relaunched = makeLibrary(localStore: files, hostConfiguration: config)
        await relaunched.restoreLibrary()
        let selected = try XCTUnwrap(files.database().musicFolderBookmark())
        XCTAssertEqual(relaunched.musicFolder?.name, "Collection")
        XCTAssertEqual(relaunched.tracks, library.tracks)
        let empty = files.root.appendingPathComponent("Empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        await relaunched.openMusicFolder(empty)?.value
        XCTAssertEqual(relaunched.musicFolder?.name, "Collection")
        XCTAssertEqual(try files.database().musicFolderBookmark(), selected)
        relaunched.cancelFolderSetup()
        _ = try await relaunched.transfer.confirmHost(address, information: hostInformation(address))
        XCTAssertNil(relaunched.musicFolder)
        XCTAssertNil(try files.database().musicFolderBookmark())
        XCTAssertEqual(relaunched.tracks, original)
        XCTAssertTrue(relaunched.showsOfflineSaveControls)
    }
#endif

    func testSampleLibraryRejectsModifiedSnapshotsAndNeverUploadsArtwork() async throws {
        let config = configuration { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/syncstr/sample/v1/catalog.json")
            XCTAssertNil(request.value(forHTTPHeaderField: "If-None-Match"))
            return HostReply(data: Data("{}".utf8))
        }
        let client = HostAPIClient(address: .samples, configuration: config)
        do { _ = try await client.catalog(etag: "previous"); XCTFail("Accepted a modified sample") }
        catch LocalMusicError.invalidData {}
        for image in [Data([1]), nil] {
            do { try await client.chooseAlbumArtwork(album: "a", image: image, etag: "t"); XCTFail("Sent a write") }
            catch HostAPIError.method {}
        }
        XCTAssertNotEqual(try HostAddress("https://ason.as.example.test"), .samples)
        XCTAssertNotEqual(try HostAddress("https://ason.as:8443"), .samples)
    }

    func testAddressScanAndLinkOnlyReadInformationUntilConfirmed() async throws {
        let link = try XCTUnwrap(URL(string: "syncstr://open?host=https%3A%2F%2Fmusic.example.test%3A8441&extra=1"))
        let reply = try informationReply(library: libraryID)
        let files = store()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            XCTAssertEqual(request.url?.absoluteString, "https://music.example.test:8441/api/v1/library")
            return reply
        })
        for input in [HostInput.text("music.example.test:8441"), .text(link.absoluteString), .link(link)] {
            let flow = HostConnectionFlow()
            await flow.read(input, using: transfer)
            guard case .confirmation(let address, let info) = flow.phase else { return XCTFail("Expected confirmation") }
            XCTAssertEqual(address.displayName, "music.example.test:8441")
            XCTAssertEqual(info.name, "Remote")
            XCTAssertNil(try files.database().hostConnection())
        }
        let invalid = try XCTUnwrap(URL(string: "syncstr://open?extra=1"))
        let flow = HostConnectionFlow()
        await flow.read(.link(invalid), using: transfer)
        guard case .failure = flow.phase else { return XCTFail("Invalid link accepted") }
    }

    func testReplacementNeedsSeparateConsentForTheDisplayedCandidate() async throws {
        let (catalog, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://music.example.test:443")
        let first = makeTransfer(store: files, hostConfiguration: configuration { _ in catalog })
        _ = try await first.confirmHost(address, information: hostInformation(address))
        try await first.disconnectHost()
        let nextID = UUID().uuidString.lowercased()
        let info = try informationReply(library: nextID)
        let data = try XCTUnwrap(String(data: catalog.data, encoding: .utf8)).replacingOccurrences(of: libraryID, with: nextID)
        let etag = try XCTUnwrap(catalog.headers["ETag"]).replacingOccurrences(of: libraryID, with: nextID)
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            request.url?.lastPathComponent == "library" ? info : HostReply(headers: ["ETag": etag], data: Data(data.utf8))
        })
        let flow = HostConnectionFlow()
        await flow.read(.text(address.origin.absoluteString), using: transfer)
        await flow.confirm(using: transfer, replacing: true)
        guard case .confirmation = flow.phase else { return XCTFail("Skipped first confirmation") }
        await flow.confirm(using: transfer)
        guard case .replacement(let candidate, let information) = flow.phase else { return XCTFail("Skipped replacement consent") }
        XCTAssertEqual(candidate.displayName, "music.example.test")
        XCTAssertEqual(information.library, nextID)
        await flow.confirm(using: transfer)
        XCTAssertNil(try files.database().hostConnection())
        XCTAssertEqual(try files.database().retainedHostLibrary(), libraryID)
        await flow.confirm(using: transfer, replacing: true)
        guard case .connected = flow.phase else { return XCTFail("Replacement failed") }
        XCTAssertEqual(try files.database().hostConnection()?.library, nextID)
    }

    func testCancelledReadDoesNotPresentConfirmationOrFailure() async throws {
        let started = expectation(description: "information request")
        let cancelled = expectation(description: "information request cancelled")
        let gate = HostResponseGate(started: started, cancelled: cancelled)
        let transfer = makeTransfer(store: store(), hostConfiguration: configuration { _ in HostReply(gate: gate) })
        let flow = HostConnectionFlow()
        let read = Task { await flow.read(.text("music.example.test"), using: transfer) }
        await fulfillment(of: [started], timeout: 3)
        read.cancel()
        await fulfillment(of: [cancelled], timeout: 3)
        await read.value
        guard case .reading = flow.phase else { return XCTFail("Cancelled read published a result") }
    }

    func testStoppingDownloadingSourceCancelsHeldRequest() async throws {
        let (reply, _, _) = try fixture()
        let started = expectation(description: "audio GET started")
        let cancelled = expectation(description: "URLProtocol stopped")
        let gate = HostResponseGate(started: started, cancelled: cancelled)
        let files = store()
        let config = configuration { $0.url?.lastPathComponent == "catalog" ? reply : HostReply(gate: gate) }
        let transfer = makeTransfer(store: files, hostConfiguration: config)
        let address = try HostAddress("https://music.example.test")
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let entry = try XCTUnwrap(files.load()?.entries.first)
        let source = try XCTUnwrap(transfer.makeLibrarySource())
        let task = Task { try await source.download(entry, cache: nil, diagnostic: nil) { _ in } }
        await fulfillment(of: [started], timeout: 3)
        source.stop()
        await fulfillment(of: [cancelled], timeout: 3)
        task.cancel()
        do { try await task.value; XCTFail("Stopped download succeeded") } catch {}
    }

    func testOnlyHTTPSOriginsAndHostLinksAreAccepted() throws {
        let address = try HostAddress("  HTTPS://Music.Example.Test:443/ \n")
        XCTAssertEqual(address.host, "music.example.test")
        XCTAssertNil(address.port)
        XCTAssertEqual(address.origin.absoluteString, "https://music.example.test")
        let link = try XCTUnwrap(URL(string: "syncstr://open?future=yes&host=https%3A%2F%2FMUSIC.example.test%3A8441"))
        XCTAssertEqual(try HostAddress(link: link).port, 8441)
        for text in ["http://example.test", "https://u:p@example.test", "https://example.test/a",
                     "https://example.test?", "https://example.test/#", "https://example.test:65536", "example.test"] {
            XCTAssertThrowsError(try HostAddress(text), text)
        }
        XCTAssertThrowsError(try HostAddress(link: XCTUnwrap(URL(string: "syncstr://open?address=https%3A%2F%2Fexample.test"))))
    }

    func testCatalogArtworkPlaybackAndOfflineShareOneVerifiedFile() async throws {
        let (reply, imageID, jpeg) = try fixture()
        let audio = expectation(description: "one audio GET across destinations")
        let duplicate = expectation(description: "duplicate audio GET while first response is held")
        duplicate.isInverted = true
        let gate = HostResponseGate(started: audio, duplicate: duplicate)
        var firstArtworkRequest = true
        let image = expectation(description: "image retry without redraw")
        audio.assertForOverFulfill = true
        image.assertForOverFulfill = true
        let address = try HostAddress("https://confirmed.example.test")
        let hash = audioSHA256
        let advertised: [String: String] = ["id": node, "address": "https://advertised.example.test", "role": "future-role"]
        let infoJSON = try JSONSerialization.data(withJSONObject: ["library": libraryID, "name": "Fixture", "marker": marker,
            "host": advertised, "hosts": [advertised], "role": "future-role", "futureField": 123] as [String: Any])
        let config = configuration { request in
            XCTAssertEqual(request.url?.host, address.host)
            switch request.url?.path {
            case "/api/v1/library": return HostReply(data: infoJSON)
            case "/api/v1/catalog": return reply
            case "/api/v1/audio/" + hash:
                return HostReply(data: Data("abc".utf8), gate: gate)
            case "/api/v1/artwork/" + imageID:
                if firstArtworkRequest { firstArtworkRequest = false; throw URLError(.networkConnectionLost) }
                image.fulfill()
                return HostReply(data: jpeg)
            default: throw URLError(.unsupportedURL)
            }
        }
        let files = store()
        let library = makeLibrary(localStore: files, hostConfiguration: config)
        let transfer = library.transfer
        let info = try await transfer.libraryInformation(at: address)
        XCTAssertEqual(info.role, "future-role")
        let result = try await transfer.confirmHost(address, information: info)
        XCTAssertEqual(result, .updated)
        XCTAssertEqual(transfer.connectionMode, "host")
        XCTAssertEqual(library.playlists.map(\.id), ["xml:list"])
        XCTAssertEqual(library.playlistConflicts, ["xml:list"])
        XCTAssertEqual(library.localCatalog?.organization?.artwork?.assets.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.artworkURL(asset: imageID).path))
        let entries = try XCTUnwrap(library.localCatalog?.entries)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].importedAlbum?.compilation, true)
        let ready = expectation(description: "stored artwork")
        let observation = library.$artworkURLs.compactMap { $0[imageID] }.first().sink { url in
            XCTAssertEqual(try? Data(contentsOf: url), jpeg)
            ready.fulfill()
        }
        XCTAssertEqual(library.albums.first?.coverArt, imageID)
        XCTAssertNil(library.artworkURL(for: imageID))
        await fulfillment(of: [image, ready], timeout: 6)
        observation.cancel()
        let stored = expectation(description: "already stored artwork")
        transfer.requestHostArtwork(imageID) { _, _ in stored.fulfill() }
        await fulfillment(of: [stored], timeout: 3)
        let offline = try XCTUnwrap(transfer.makeLibrarySource())
        defer { offline.stop() }
        async let playback = transfer.playbackFile(entries[0].track)
        await fulfillment(of: [audio], timeout: 3)
        let saving = expectation(description: "second download started")
        let save = Task {
            try await offline.download(entries[1], cache: nil, diagnostic: nil) { if $0 == 0 { saving.fulfill() } }
        }
        await fulfillment(of: [saving], timeout: 3)
        await fulfillment(of: [duplicate], timeout: 0.2)
        gate.release()
        try await save.value
        let playbackURL = try await playback
        XCTAssertEqual(try Data(contentsOf: playbackURL), Data("abc".utf8))
        XCTAssertEqual(try Data(contentsOf: files.fileURL(entries[1])), Data("abc".utf8))
        try await transfer.disconnectHost()
        XCTAssertNil(try files.database().hostConnection())
        XCTAssertEqual(transfer.connectionMode, "offline")
        let playerReady = expectation(description: "host-only save reached the player after relaunch")
        let reopened = makeLibrary(makePlayer: { url in
            XCTAssertEqual(url, files.fileURL(entries[1]))
            XCTAssertEqual(try? Data(contentsOf: url), Data("abc".utf8))
            playerReady.fulfill()
            return AVPlayer()
        }, localStore: files, hostConfiguration: config)
        await reopened.openSavedLocalLibrary()
        XCTAssertEqual(reopened.localCatalog?.id, libraryID)
        reopened.play(entries[1].track)
        await fulfillment(of: [playerReady], timeout: 3)
        XCTAssertEqual(reopened.artworkURL(for: imageID), files.artworkURL(asset: imageID))
        XCTAssertEqual(try Data(contentsOf: files.fileURL(entries[1])), Data("abc".utf8))
    }

    func testConditionalRefreshFailureAndChangedLibraryPreservePublishedSnapshot() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let host = HostLibraryInfo.Host(id: node, address: address.origin.absoluteString)
        let first = HostLibraryInfo(library: libraryID, name: "Fixture", host: host, hosts: [host], role: "primary", marker: marker)
        let initial = makeTransfer(store: files, hostConfiguration: configuration { _ in reply })
        _ = try await initial.confirmHost(address, information: first)
        let otherID = "6208d00e-4bb5-401e-9faf-ad20fd6dad79"
        let changed = HostLibraryInfo(library: otherID, name: "Other fixture", host: host, hosts: [host], role: "primary", marker: marker)
        let confirmation = try await initial.confirmHost(address, information: changed)
        XCTAssertEqual(confirmation, .differentLibrary(otherID))
        XCTAssertEqual(initial.hostConnection?.library, libraryID)
        let other = try XCTUnwrap(String(data: reply.data, encoding: .utf8)).replacingOccurrences(of: libraryID, with: otherID)
        let etag = try XCTUnwrap(reply.headers["ETag"])
        for scenario in ["unchanged", "offline", "different"] {
            let config = configuration { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), etag)
                switch scenario {
                case "unchanged": return HostReply(status: 304)
                case "different": return HostReply(headers: ["ETag": etag.replacingOccurrences(of: first.library, with: otherID)], data: Data(other.utf8))
                default: throw URLError(.notConnectedToInternet)
                }
            }
            let reopened = makeTransfer(store: files, hostConfiguration: config)
            await reopened.restoreHost()
            reopened.connected = true
            reopened.onCatalog = { _ in XCTFail("Replaced the stored catalog") }
            do {
                let result = try await reopened.refreshHost()
                XCTAssertEqual(result, scenario == "unchanged" ? .unchanged : .differentLibrary(otherID))
                XCTAssertEqual(reopened.connected, scenario == "unchanged")
                XCTAssertNotEqual(scenario, "offline")
            } catch {
                XCTAssertEqual(scenario, "offline")
                XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
            }
            XCTAssertEqual(try files.load()?.id, libraryID)
            XCTAssertEqual(try files.database().hostConnection()?.etag, etag)
            XCTAssertEqual(try files.database().playlistDocuments().documents.map(\.id), ["xml:list"])
        }
    }

    func testLastRefreshSurvivesRelaunchAndEndsWithTheConnection() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let initial = makeTransfer(store: files, hostConfiguration: configuration { _ in reply })
        _ = try await initial.confirmHost(address, information: hostInformation(address))
        let confirmed = try XCTUnwrap(initial.hostRefreshedAt)

        let reopened = makeTransfer(store: files, hostConfiguration: configuration { _ in HostReply(status: 304) })
        await reopened.restoreHost()
        XCTAssertEqual(try XCTUnwrap(reopened.hostRefreshedAt).timeIntervalSince1970, confirmed.timeIntervalSince1970, accuracy: 1)
        let result = try await reopened.refreshHost()
        XCTAssertEqual(result, .unchanged)
        let refreshed = try XCTUnwrap(reopened.hostRefreshedAt)
        XCTAssertGreaterThanOrEqual(refreshed, confirmed)
        XCTAssertEqual(try XCTUnwrap(files.database().hostRefreshedAt()).timeIntervalSince1970, refreshed.timeIntervalSince1970, accuracy: 0.001)

        try await reopened.disconnectHost()
        XCTAssertNil(reopened.hostRefreshedAt)
        XCTAssertNil(try files.database().hostRefreshedAt())
    }

    func testUnreadableStoredEntryMakesTheNextRefreshFetchTheWholeCatalog() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let initial = makeTransfer(store: files, hostConfiguration: configuration { _ in reply })
        _ = try await initial.confirmHost(address, information: hostInformation(address))
        try breakStoredHostEntry("track-b", in: files)

        let tags = CatalogRequestTags()
        let reopened = makeTransfer(store: files, hostConfiguration: configuration { request in
            guard request.url?.lastPathComponent == "catalog" else { return reply }
            let tag = request.value(forHTTPHeaderField: "If-None-Match")
            tags.append(tag)
            return tag == nil ? reply : HostReply(status: 304)
        })
        var published: [String] = []
        reopened.onCatalog = { published = $0.catalog.entries.map(\.track.id) }
        await reopened.restoreHost()
        XCTAssertEqual(published, ["track-a"])

        let first = try await reopened.refreshHost()
        XCTAssertEqual(first, .updated)
        XCTAssertEqual(published, ["track-a", "track-b"])
        XCTAssertEqual(try files.database().snapshot()?.unreadableEntries, 0)
        let second = try await reopened.refreshHost()
        XCTAssertEqual(second, .unchanged)
        XCTAssertEqual(tags.values.map { $0 == nil }, [true, false])
    }

    func testReconnectingToTheSameHostRepairsARowThatBrokeAfterLaunch() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let tags = CatalogRequestTags()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            guard request.url?.lastPathComponent == "catalog" else { return reply }
            let tag = request.value(forHTTPHeaderField: "If-None-Match")
            tags.append(tag)
            return tag == nil ? reply : HostReply(status: 304)
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        try breakStoredHostEntry("track-b", in: files)

        let result = try await transfer.confirmHost(address, information: hostInformation(address))
        XCTAssertEqual(result, .updated)
        XCTAssertEqual(try files.database().snapshot()?.unreadableEntries, 0)
        XCTAssertEqual(tags.values.map { $0 == nil }, [true, true])
    }

    func testHealthyTrackAfterABrokenOneInTheSameAlbumStillDownloads() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let tags = CatalogRequestTags()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            switch request.url?.path {
            case "/api/v1/catalog":
                // Only the first fetch succeeds, so a repair fails and the broken track stays unreadable.
                let tag = request.value(forHTTPHeaderField: "If-None-Match")
                tags.append(tag)
                if tag == nil, tags.values.count > 1 { throw URLError(.cannotConnectToHost) }
                return tag == nil ? reply : HostReply(status: 304)
            case "/api/v1/audio/" + self.audioSHA256: return HostReply(data: Data("abc".utf8))
            default: throw URLError(.unsupportedURL)
            }
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let entries = try XCTUnwrap(files.database().snapshot()?.catalog.entries)
        try breakStoredHostEntry("track-a", in: files)
        transfer.saveRetryInterval = .seconds(60)
        transfer.saveRequests = [OfflineSaveRequest(id: "album", library: libraryID, entries: entries)]
        let saved = expectation(description: "healthy track saved")
        let observation = transfer.$saveRequests
            .filter { $0.first?.state == .waiting && $0.first?.completed.contains(entries[1].trackSaveIdentity) == true }
            .first().sink { _ in saved.fulfill() }
        transfer.resumeSaves(explicit: "album")
        await fulfillment(of: [saved], timeout: 15)
        XCTAssertTrue(try files.database().hasAudioPin(entries[1]))
        observation.cancel()
        transfer.stopSaveWorker()
    }

    func testSavingAnUnreadableTrackRepairsTheCatalogAndThenSavesIt() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let tags = CatalogRequestTags()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            switch request.url?.path {
            case "/api/v1/catalog":
                let tag = request.value(forHTTPHeaderField: "If-None-Match")
                tags.append(tag)
                return tag == nil ? reply : HostReply(status: 304)
            case "/api/v1/audio/" + self.audioSHA256: return HostReply(data: Data("abc".utf8))
            default: throw URLError(.unsupportedURL)
            }
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let track = try XCTUnwrap(files.database().snapshot()?.catalog.entries.last?.track)
        try breakStoredHostEntry(track.id, in: files)
        transfer.saveRetryInterval = .milliseconds(200)
        let complete = expectation(description: "save completed after the repair")
        let observation = transfer.$saveRequests.filter { $0.first?.state == .complete }.first().sink { _ in complete.fulfill() }
        await transfer.requestSave([track], scope: "track")
        await fulfillment(of: [complete], timeout: 15)
        XCTAssertEqual(try files.database().snapshot()?.unreadableEntries, 0)
        XCTAssertTrue(tags.values.dropFirst().contains(nil), "The repair asked for the whole catalog")
        observation.cancel()
    }

    func testSaveAskedForWithAnUnreadableTrackKeepsItWaitingAndSavesTheRest() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let tags = CatalogRequestTags()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            switch request.url?.path {
            case "/api/v1/catalog":
                // Only the first fetch succeeds, so a repair fails and the broken track stays unreadable.
                let tag = request.value(forHTTPHeaderField: "If-None-Match")
                tags.append(tag)
                if tag == nil, tags.values.count > 1 { throw URLError(.cannotConnectToHost) }
                return tag == nil ? reply : HostReply(status: 304)
            case "/api/v1/audio/" + self.audioSHA256: return HostReply(data: Data("abc".utf8))
            default: throw URLError(.unsupportedURL)
            }
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let entries = try XCTUnwrap(files.database().snapshot()?.catalog.entries)
        try breakStoredHostEntry("track-b", in: files)
        transfer.saveRetryInterval = .seconds(60)
        let saved = expectation(description: "readable track saved")
        let observation = transfer.$saveRequests
            .filter { $0.first?.state == .waiting && $0.first?.completed.contains(entries[0].trackSaveIdentity) == true }
            .first().sink { _ in saved.fulfill() }
        await transfer.requestSave(entries.map(\.track), scope: "album")
        await fulfillment(of: [saved], timeout: 15)
        XCTAssertEqual(transfer.saveRequests.first?.entries.map(\.track.id), ["track-a"])
        XCTAssertEqual(transfer.saveRequests.first?.unresolved.map(\.id), ["track-b"])
        let queue = try JSONDecoder().decode([OfflineSaveRequest].self,
                                             from: Data(contentsOf: files.root.appendingPathComponent("offline-saves.json")))
        XCTAssertEqual(queue.first?.unresolved.map(\.id), ["track-b"])
        observation.cancel()
        transfer.stopSaveWorker()
    }

    func testSavesOfAKeylessRowWaitUntilTheCatalogIsWholeAgain() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let tags = CatalogRequestTags()
        let repairable = LockedFlag()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            switch request.url?.path {
            case "/api/v1/catalog":
                let tag = request.value(forHTTPHeaderField: "If-None-Match")
                tags.append(tag)
                if tag == nil, tags.values.count > 1, !repairable.value { throw URLError(.cannotConnectToHost) }
                return tag == nil ? reply : HostReply(status: 304)
            case "/api/v1/audio/" + self.audioSHA256: return HostReply(data: Data("abc".utf8))
            default: throw URLError(.unsupportedURL)
            }
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let entries = try XCTUnwrap(files.database().snapshot()?.catalog.entries)
        try clearStoredHostEntryKey("track-b", in: files)
        transfer.saveRetryInterval = .milliseconds(100)
        transfer.catalogRepairInterval = .zero
        transfer.saveRequests = [OfflineSaveRequest(id: "existing", library: libraryID, entries: [entries[1]])]
        await transfer.requestSave([entries[1].track], scope: "new")
        XCTAssertEqual(transfer.saveRequests.first { $0.id == "new" }?.unresolved.map(\.id), ["track-b"])
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(Set(transfer.saveRequests.map(\.state)), [.waiting], "Neither save fails while the row has no key")

        repairable.value = true
        let complete = expectation(description: "both saves complete after the repair")
        let observation = transfer.$saveRequests
            .filter { $0.count == 2 && $0.allSatisfy { $0.state == .complete } }
            .first().sink { _ in complete.fulfill() }
        transfer.resumeSaves()
        await fulfillment(of: [complete], timeout: 15)
        observation.cancel()
    }

    func testManualSaveStaysManualAcrossTheRepairOnCellular() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            switch request.url?.path {
            case "/api/v1/catalog":
                return request.value(forHTTPHeaderField: "If-None-Match") == nil ? reply : HostReply(status: 304)
            case "/api/v1/audio/" + self.audioSHA256: return HostReply(data: Data("abc".utf8))
            default: throw URLError(.unsupportedURL)
            }
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let track = try XCTUnwrap(files.database().snapshot()?.catalog.entries.last?.track)
        try breakStoredHostEntry(track.id, in: files)
        // Cellular with automatic transfer off: only a save the person asked for may download.
        transfer.savePathOverride = (cellular: true, permitsAutomatic: false)
        transfer.saveRetryInterval = .milliseconds(100)
        let complete = expectation(description: "manual save completed after the repair")
        let observation = transfer.$saveRequests.filter { $0.first?.state == .complete }.first().sink { _ in complete.fulfill() }
        await transfer.requestSave([track], scope: "track")
        await fulfillment(of: [complete], timeout: 15)
        XCTAssertTrue(try files.database().hasAudioPin(XCTUnwrap(files.database().snapshot()?.catalog.entries.last)))
        observation.cancel()
    }

    func testRepairJoinsTheWholeCatalogFetchAlreadyRunning() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let initial = makeTransfer(store: files, hostConfiguration: configuration { _ in reply })
        _ = try await initial.confirmHost(address, information: hostInformation(address))
        try breakStoredHostEntry("track-b", in: files)

        let tags = CatalogRequestTags()
        let entered = expectation(description: "whole fetch started")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            guard request.url?.path == "/api/v1/catalog" else { throw URLError(.unsupportedURL) }
            let tag = request.value(forHTTPHeaderField: "If-None-Match")
            tags.append(tag)
            if tag == nil, tags.values.filter({ $0 == nil }).count == 1 {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 10)
            }
            throw URLError(.cannotConnectToHost)
        })
        let start = ContinuousClock.now
        var now = start
        transfer.catalogRepairNow = { now }
        await transfer.restoreHost()
        transfer.refreshConnection()
        await fulfillment(of: [entered], timeout: 10)
        // The fetch has run for longer than an interval, so only its being in flight holds this repair back:
        // the save worker's request rides on it instead of queueing another refresh.
        now = start + transfer.catalogRepairInterval + .seconds(1)
        transfer.requestCatalogRepair(1, for: libraryID)
        release.signal()
        await transfer.waitForHostOperations()
        XCTAssertEqual(tags.values.count, 1, "No refresh was queued behind the whole fetch")

        // The interval counts from the start of that fetch; counted from its end, this repair would be held back.
        transfer.requestCatalogRepair(1, for: libraryID)
        await transfer.waitForHostOperations()
        XCTAssertEqual(tags.values.map { $0 == nil }, [true, true])

        // Half an interval after the second fetch started, another repair waits.
        now = start + transfer.catalogRepairInterval + .seconds(1) + transfer.catalogRepairInterval / 2
        transfer.requestCatalogRepair(1, for: libraryID)
        await transfer.waitForHostOperations()
        XCTAssertEqual(tags.values.count, 2)
    }

    func testRepairAskedForWhileARefreshIsBeingPreparedJoinsIt() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let initial = makeTransfer(store: files, hostConfiguration: configuration { _ in reply })
        _ = try await initial.confirmHost(address, information: hostInformation(address))
        try breakStoredHostEntry("track-b", in: files)

        let tags = CatalogRequestTags()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            guard request.url?.path == "/api/v1/catalog" else { throw URLError(.unsupportedURL) }
            tags.append(request.value(forHTTPHeaderField: "If-None-Match"))
            throw URLError(.cannotConnectToHost)
        })
        await transfer.restoreHost()
        // Holding the catalog queue keeps the refresh between its start and the ETag decision.
        let hold = DispatchSemaphore(value: 0)
        defer { hold.signal() }
        let entered = DispatchSemaphore(value: 0)
        let blocker = Task.detached { try await CatalogStorage.shared.perform { entered.signal(); _ = hold.wait(timeout: .now() + 15) } }
        let holding = await Task.detached { entered.wait(timeout: .now() + 15) }.value
        guard holding == .success else { return XCTFail("The catalog queue was not held") }
        let preparing = expectation(description: "refresh is being prepared")
        transfer.onHostRefreshPreparing = { preparing.fulfill() }
        transfer.refreshConnection()
        await fulfillment(of: [preparing], timeout: 10)
        transfer.onHostRefreshPreparing = nil
        transfer.requestCatalogRepair(1, for: libraryID)
        hold.signal()
        try await blocker.value
        // A repair that did not ride would have queued a second refresh, which this waits for as well.
        await transfer.waitForHostOperations()
        XCTAssertEqual(tags.values.filter { $0 == nil }.count, 1, "The repair rode on the refresh being prepared")
        XCTAssertEqual(tags.values.count, 1)
    }

    func testRefreshThePersonAsksForRepairsARowThatBrokeAfterLaunch() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let tags = CatalogRequestTags()
        let broken = LockedFlag()
        let asked = expectation(description: "the whole catalog was asked for after the row broke")
        asked.assertForOverFulfill = false
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { request in
            guard request.url?.lastPathComponent == "catalog" else { return reply }
            let tag = request.value(forHTTPHeaderField: "If-None-Match")
            tags.append(tag)
            if tag == nil, broken.value { asked.fulfill() }
            return tag == nil ? reply : HostReply(status: 304)
        })
        _ = try await library.transfer.confirmHost(address, information: hostInformation(address))
        // A repair ran just now, so an automatic refresh would keep the ETag for the whole interval.
        library.transfer.catalogRepairInterval = .seconds(3600)
        library.transfer.requestCatalogRepair(1, for: libraryID)
        // The repair has written its catalog before the row breaks. Otherwise its write could hold the database
        // while the row is being broken, or repair the row in place of the refresh below.
        await library.transfer.waitForHostOperations()
        XCTAssertEqual(tags.values.map { $0 == nil }, [true, true])
        try breakStoredHostEntry("track-b", in: files)
        broken.value = true

        // The sidebar button and pull to refresh are the person's request: no interval, and the stored rows are checked.
        library.reload()
        await fulfillment(of: [asked], timeout: 15)
        await library.transfer.waitForHostOperations()
        XCTAssertEqual(try files.database().snapshot()?.unreadableEntries, 0)
    }

    func testRefreshThePersonAsksForReachesTheHostWhenTheStoredHeaderBroke() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let tags = CatalogRequestTags()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            guard request.url?.lastPathComponent == "catalog" else { return reply }
            let tag = request.value(forHTTPHeaderField: "If-None-Match")
            tags.append(tag)
            return tag == nil ? reply : HostReply(status: 304)
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(files.root.appendingPathComponent("catalog.sqlite").path, &connection), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(connection, "UPDATE host_connection SET header = '{'", nil, nil, nil), SQLITE_OK)
        sqlite3_close(connection)
        XCTAssertThrowsError(try files.database().snapshot())

        // An unreadable stored catalog must not stop the refresh before the host is asked for the whole one.
        _ = try await transfer.refreshHost()
        XCTAssertEqual(tags.values.last ?? "missing", nil)
        XCTAssertEqual(try files.database().snapshot()?.unreadableEntries, 0)
    }

    func testRowStillUnreadableAfterTheWholeCatalogIsRecordedAsTheHosts() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            guard request.url?.lastPathComponent == "catalog" else { return reply }
            return request.value(forHTTPHeaderField: "If-None-Match") == nil ? reply : HostReply(status: 304)
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        try breakStoredHostEntry("track-b", in: files)
        // The whole catalog is written again, and the row breaks once more right after, as if the host sent it unusable.
        let result = try await transfer.confirmHost(address, information: hostInformation(address)) {
            try? breakStoredHostEntry("track-b", in: files)
        }
        XCTAssertEqual(result, .updated)
        XCTAssertEqual(transfer.unrepairableIDs, ["track-b"])
    }

    func testSaveOfAnUnreadableTrackFailsWhenTheHostAnswersWithAnUnusableCatalog() async throws {
        let (reply, _, _) = try fixture()
        // The host's catalog now holds a track this app cannot use, so the whole answer is rejected.
        let (unusable, _, _) = try fixture(secondHash: "not-a-hash")
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let tags = CatalogRequestTags()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            guard request.url?.path == "/api/v1/catalog" else { throw URLError(.unsupportedURL) }
            tags.append(request.value(forHTTPHeaderField: "If-None-Match"))
            return tags.values.count == 1 ? reply : unusable
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let track = try XCTUnwrap(files.database().snapshot()?.catalog.entries.last?.track)
        try breakStoredHostEntry(track.id, in: files)
        transfer.saveRetryInterval = .seconds(60)
        let failed = expectation(description: "the save failed instead of waiting for another repair")
        let observation = transfer.$saveRequests.filter { $0.first?.state == .failed }.first().sink { _ in failed.fulfill() }
        await transfer.requestSave([track], scope: "track")
        await fulfillment(of: [failed], timeout: 15)
        observation.cancel()
        XCTAssertEqual(tags.values.map { $0 == nil }, [true, true], "One repair asked for the whole catalog")
        XCTAssertTrue(transfer.hostCatalogRejected)
        XCTAssertEqual(transfer.saveRequests.first?.trackFailures,
                       [track.id: String(localized: "This song can't be saved because its details in the host library couldn't be read.")])
    }

    func testRetryingAnAlbumRepairsATrackTheListNoLongerShows() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let tags = CatalogRequestTags()
        let repair = expectation(description: "the retry asked for the whole catalog at once")
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            switch request.url?.path {
            case "/api/v1/catalog":
                let tag = request.value(forHTTPHeaderField: "If-None-Match")
                tags.append(tag)
                let whole = tags.values.filter { $0 == nil }.count
                // Only the first fetch succeeds, so the row stays unreadable.
                if tag == nil, whole > 1 {
                    if whole == 3 { repair.fulfill() }
                    throw URLError(.cannotConnectToHost)
                }
                return tag == nil ? reply : HostReply(status: 304)
            case "/api/v1/audio/" + self.audioSHA256: return HostReply(data: Data("abc".utf8))
            default: throw URLError(.unsupportedURL)
            }
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let entries = try XCTUnwrap(files.database().snapshot()?.catalog.entries)
        try breakStoredHostEntry("track-b", in: files)
        // A repair has just been tried, so the worker would wait a whole interval before the next one.
        transfer.catalogRepairInterval = .seconds(3600)
        _ = try? await transfer.refreshHost()
        XCTAssertEqual(tags.values.map { $0 == nil }, [true, true])
        // The album failed on the row the host sent unusable, and the list now shows only the other track.
        transfer.unrepairableIDs = ["track-b"]
        transfer.saveRequests = [OfflineSaveRequest(id: "album", library: libraryID, entries: [entries[0]], state: .failed,
                                                    unresolved: [entries[1].track], manual: true, trackFailures: ["track-b": "fixture"])]
        transfer.saveRetryInterval = .seconds(60)
        await transfer.requestSave([entries[0].track], scope: "album")
        XCTAssertEqual(transfer.unrepairableIDs, [])
        XCTAssertEqual(transfer.saveRequests.first?.unresolved.map(\.id), ["track-b"])
        XCTAssertEqual(transfer.saveRequests.first?.trackFailures, [:])
        await fulfillment(of: [repair], timeout: 15)
        transfer.stopSaveWorker()
    }

    func testRefreshThatFailsLeavesWaitingSavesToTheirRetry() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let reachable = LockedFlag()
        reachable.value = true
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            guard request.url?.path == "/api/v1/catalog" else { throw URLError(.unsupportedURL) }
            guard reachable.value else { throw URLError(.cannotConnectToHost) }
            return request.value(forHTTPHeaderField: "If-None-Match") == nil ? reply : HostReply(status: 304)
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let track = try XCTUnwrap(files.database().snapshot()?.catalog.entries.last?.track)
        try breakStoredHostEntry(track.id, in: files)
        reachable.value = false
        // A repair has just failed, so the worker below asks for none and only schedules its retry.
        transfer.catalogRepairInterval = .seconds(3600)
        _ = try? await transfer.refreshHost()
        transfer.saveRetryInterval = .seconds(60)
        transfer.saveRequests = [OfflineSaveRequest(id: "track", library: libraryID, entries: [], unresolved: [track], manual: true)]
        transfer.resumeSaves()
        try await waitFor { transfer.saveWorker == nil && transfer.stoppingSaveWorkers.isEmpty }
        let scheduled = try XCTUnwrap(transfer.saveRetry)

        _ = try? await transfer.refreshHost()
        XCTAssertNil(transfer.saveWorker, "A refresh that failed changed nothing for the waiting save")
        XCTAssertFalse(scheduled.isCancelled)

        // With no retry left, for example after the network path changed, a failed refresh schedules one.
        transfer.stopSaveWorker()
        XCTAssertNil(transfer.saveRetry)
        _ = try? await transfer.refreshHost()
        XCTAssertNil(transfer.saveWorker)
        XCTAssertNotNil(transfer.saveRetry)

        // A refresh the host answers may have repaired the row, so the save starts at once.
        reachable.value = true
        let waiting = try XCTUnwrap(transfer.saveRetry)
        let result = try await transfer.refreshHost()
        XCTAssertEqual(result, .updated)
        XCTAssertTrue(waiting.isCancelled)
        transfer.stopSaveWorker()
    }

    func testUsableAnswerFromTheHostLetsRepairsBeTriedAgain() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let changed = LockedFlag()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            guard request.url?.lastPathComponent == "catalog" else { return reply }
            return request.value(forHTTPHeaderField: "If-None-Match") == nil || changed.value ? reply : HostReply(status: 304)
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        // Both an unchanged catalog and a new one that leaves no row unreadable end what earlier answers recorded.
        for updated in [false, true] {
            transfer.unrepairableIDs = ["track-b"]
            transfer.hostCatalogRejected = true
            changed.value = updated
            let result = try await transfer.refreshHost()
            XCTAssertEqual(result, updated ? .updated : .unchanged)
            XCTAssertEqual(transfer.unrepairableIDs, [])
            XCTAssertFalse(transfer.hostCatalogRejected)
        }
    }

    func testAutomaticRefreshWithinTheIntervalSendsTheETag() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let initial = makeTransfer(store: files, hostConfiguration: configuration { _ in reply })
        _ = try await initial.confirmHost(address, information: hostInformation(address))
        try breakStoredHostEntry("track-b", in: files)

        let tags = CatalogRequestTags()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            guard request.url?.path == "/api/v1/catalog" else { throw URLError(.unsupportedURL) }
            tags.append(request.value(forHTTPHeaderField: "If-None-Match"))
            throw URLError(.cannotConnectToHost)
        })
        let start = ContinuousClock.now
        transfer.catalogRepairNow = { start }
        await transfer.restoreHost()
        transfer.refreshConnection()
        for _ in 0..<500 where tags.values.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(tags.values, [nil], "The first refresh after reading broken rows fetches the whole catalog")

        // The repair failed and the interval has not passed, so the next automatic refresh keeps the ETag.
        transfer.refreshConnection()
        for _ in 0..<500 where tags.values.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(tags.values.count, 2)
        XCTAssertNotNil(tags.values.last ?? nil)
    }

    func testRowWithoutAKeyMakesReconnectingFetchTheWholeCatalog() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let tags = CatalogRequestTags()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            guard request.url?.lastPathComponent == "catalog" else { return reply }
            let tag = request.value(forHTTPHeaderField: "If-None-Match")
            tags.append(tag)
            return tag == nil ? reply : HostReply(status: 304)
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        try clearStoredHostEntryKey("track-b", in: files)
        XCTAssertEqual(try files.database().snapshot()?.unreadableEntries, 1)

        let result = try await transfer.confirmHost(address, information: hostInformation(address))
        XCTAssertEqual(result, .updated)
        XCTAssertEqual(try files.database().snapshot()?.unreadableEntries, 0)
        XCTAssertEqual(tags.values.map { $0 == nil }, [true, true])
    }

    func testCommittedSwitchIsPublishedBeforeConditionalRefresh() async throws {
        let (reply, _, _) = try fixture()
        let a = try HostAddress("https://first.example.test")
        let b = try HostAddress("https://second.example.test")
        var body = try XCTUnwrap(JSONSerialization.jsonObject(with: reply.data) as? [String: Any])
        body["marker"] = "second-marker"
        body["name"] = "Second catalog"
        body["playlists"] = []
        let tag = "W/\"\(libraryID).second-marker\""
        let replacement = HostReply(headers: ["ETag": tag], data: try JSONSerialization.data(withJSONObject: body))
        for restoreFirst in [false, true] {
            let files = store()
            let library = makeLibrary(localStore: files, hostConfiguration: configuration { request in
                if request.url?.host == a.host { return reply }
                XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), tag)
                return HostReply(status: 304)
            })
            _ = try await library.transfer.confirmHost(a, information: hostInformation(a))
            // Leave the same durable state as a host switch cancelled immediately after commit.
            let writer = makeTransfer(store: files, hostConfiguration: configuration { _ in replacement })
            _ = try await writer.confirmHost(b, information: hostInformation(b))
            library.transfer.cancel()
            XCTAssertEqual(library.localCatalog?.name, "Fixture")
            XCTAssertFalse(library.playlists.isEmpty)
            if restoreFirst { await library.transfer.restoreHost() }
            let result = try await library.transfer.refreshHost()
            XCTAssertEqual(result, .unchanged)
            XCTAssertEqual(library.transfer.hostConnection?.address, b)
            XCTAssertEqual(library.localCatalog?.name, "Second catalog")
            XCTAssertTrue(library.playlists.isEmpty)
        }
    }

    func testHashNamedHostAudioPlaysUsingItsFileFormat() async throws {
        let files = store()
        try files.prepare()
        for suffix in ["mp3", "m4a", "flac"] {
            let original = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "untagged", withExtension: suffix))
            let hash = try LocalMusicStore.digest(file: original)
            let file = files.root.appendingPathComponent(hash + ".audio")
            try FileManager.default.copyItem(at: original, to: file)
            let player = SharedAudioPlayback.player(file)
            let asset = try XCTUnwrap(player.currentItem?.asset)
            let playable = try await asset.load(.isPlayable)
            let duration = try await asset.load(.duration)
            XCTAssertTrue(playable, suffix)
            XCTAssertGreaterThan(duration.seconds, 0, suffix)
        }
    }

    func testRestoreKeepsHostSaveAlongsideSuffixlessV5Request() throws {
        let files = store()
        try files.prepare()
        let entry = LocalEntry(track: Track(id: "track", title: "Fixture", artist: "Fixture", suffix: "wav", size: 3), sha256: audioSHA256)
        var legacy = entry
        legacy.track.suffix = nil
        let requests = [
            OfflineSaveRequest(id: "old", library: "v5", entries: [legacy]),
            OfflineSaveRequest(id: "host", library: libraryID, entries: [entry])
        ]
        let url = files.root.appendingPathComponent("offline-saves.json")
        try JSONEncoder().encode(requests).write(to: url)

        let transfer = makeTransfer(store: files)
        XCTAssertEqual(transfer.saveRequests.map(\.id), ["host"])
        let persisted = try JSONDecoder().decode([OfflineSaveRequest].self, from: Data(contentsOf: url))
        XCTAssertEqual(persisted.map(\.id), ["host"])
        XCTAssertEqual(persisted.first?.entries, [entry])
    }

    func testRestoreKeepsValidEntryInMixedV5Request() async throws {
        for state in [OfflineSaveRequest.State.saving, .failed] {
            let files = store()
            try files.prepare()
            let valid = LocalEntry(track: Track(id: "track-a", title: "Fixture", artist: nil, suffix: "wav", size: 3), sha256: audioSHA256)
            let invalid = LocalEntry(track: Track(id: "track-b", title: "Fixture", artist: nil, size: 3), sha256: String(repeating: "b", count: 64))
            let request = OfflineSaveRequest(id: "album", library: libraryID, entries: [invalid, valid],
                                             completed: [invalid.saveIdentity, valid.saveIdentity], state: state,
                                             trackFailures: state == .failed ? [invalid.track.id: "Old v5 track failed"] : [:])
            let url = files.root.appendingPathComponent("offline-saves.json")
            try JSONEncoder().encode([request]).write(to: url)
            let library = makeLibrary(localStore: files)
            library.transfer.setSavesBackgrounded(true)
            let persisted = try JSONDecoder().decode([OfflineSaveRequest].self, from: Data(contentsOf: url))
            for queue in [library.transfer.saveRequests, persisted] {
                XCTAssertEqual(queue.map(\.id), ["album"])
                let restored = try XCTUnwrap(queue.first)
                XCTAssertEqual(restored.library, libraryID)
                XCTAssertEqual(restored.entries, [valid])
                XCTAssertEqual(restored.completed, [valid.saveIdentity])
                XCTAssertEqual(restored.state, .waiting, "restored from \(state)")
                XCTAssertEqual(restored.trackFailures, [:])
            }
        }
        let files = store()
        try files.prepare()
        let valid = LocalEntry(track: Track(id: "track-a", title: "Fixture", artist: nil, suffix: "wav", size: 3), sha256: audioSHA256)
        let invalid = LocalEntry(track: Track(id: "track-b", title: "Fixture", artist: nil, size: 3), sha256: String(repeating: "b", count: 64))
        try JSONEncoder().encode([OfflineSaveRequest(id: "album", library: libraryID, entries: [invalid, valid], state: .saving)])
            .write(to: files.root.appendingPathComponent("offline-saves.json"))
        let (reply, _, _) = try fixture(secondHash: invalid.sha256)
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { _ in reply })
        library.transfer.setSavesBackgrounded(true)
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await library.transfer.confirmHost(address, information: hostInformation(address))
        XCTAssertEqual(library.localCatalog?.id, libraryID)
        XCTAssertTrue(library.localCatalog?.entries.contains { $0.trackSaveIdentity == valid.trackSaveIdentity } == true)
    }

    func testRestoreKeepsFailureOfRequestWithOnlyValidEntries() throws {
        let files = store()
        try files.prepare()
        let valid = LocalEntry(track: Track(id: "track-a", title: "Fixture", artist: nil, suffix: "wav", size: 3), sha256: audioSHA256)
        let url = files.root.appendingPathComponent("offline-saves.json")
        // A queue from before failures were kept per track: the request has one message and no failed IDs.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(
            OfflineSaveRequest(id: "album", library: libraryID, entries: [valid], state: .failed))) as? [String: Any])
        old["trackFailures"] = nil
        old["error"] = "Storage is full"
        try JSONSerialization.data(withJSONObject: [old]).write(to: url)
        let library = makeLibrary(localStore: files)
        library.transfer.setSavesBackgrounded(true)
        let persisted = try JSONDecoder().decode([OfflineSaveRequest].self, from: Data(contentsOf: url))
        for queue in [library.transfer.saveRequests, persisted] {
            let restored = try XCTUnwrap(queue.first)
            XCTAssertEqual(restored.state, .failed)
            // The track that was not saved is the one that failed.
            XCTAssertEqual(restored.trackFailures, [valid.track.id: "Storage is full"])
        }
    }

    func testSuccessfulPlaylistReloadClearsPreviousMessage() async {
        let library = makeLibrary(localStore: store())
        library.playlistMessage = "Previous load failed"
        await library.refreshPlaylists()
        XCTAssertNil(library.playlistMessage)
    }

    func testHostFindsLegacySaveAndResolvesQueuedEntryByTrackAndHash() async throws {
        var (reply, _, _) = try fixture()
        reply.data = Data(String(decoding: reply.data, as: UTF8.self)
            .replacingOccurrences(of: "track-a", with: "A").replacingOccurrences(of: "track-b", with: "B").utf8)
        let files = store()
        try files.prepare()
        let address = try HostAddress("https://confirmed.example.test")
        let config = configuration { request in
            XCTAssertEqual(request.url?.lastPathComponent, "catalog", "Redownloaded an existing verified file")
            return reply
        }
        let library = makeLibrary(localStore: files, hostConfiguration: config)
        let client = HostAPIClient(address: address, configuration: config)
        defer { client.stop() }
        guard case .updated(let update) = try await client.catalog(etag: nil) else { return XCTFail("Missing fixture") }
        let entries = update.catalog.entries
        let old = entries[0]
        let legacy = files.root.appendingPathComponent(old.sha256 + ".audio")
        try Data("abc".utf8).write(to: legacy)
        try files.database().saveAudioPin(old)
        library.transfer.setSavesBackgrounded(true)
        var waiting = entries[1]
        waiting.track.addedAt = 1
        let legacyRequests = [OfflineSaveRequest(id: "waiting", library: libraryID, entries: [waiting])]
        try JSONEncoder().encode(legacyRequests).write(to: files.root.appendingPathComponent("offline-saves.json"))
        library.transfer.restoreSaves()
        XCTAssertEqual(library.transfer.saveRequests.first?.entries, [waiting])
        _ = try await library.transfer.confirmHost(address, information: hostInformation(address))
        try await waitFor { library.hasManagedCopy(entries[0].track) }
        XCTAssertTrue(library.hasManagedCopy(entries[0].track))
        XCTAssertFalse(library.hasManagedCopy(entries[1].track))
        let playback = try await library.transfer.playbackFile(entries[0].track, allowAcquisition: false)
        XCTAssertEqual(playback, legacy)
        library.transfer.setSavesBackgrounded(false)
        try await waitFor { library.transfer.saveRequests.first?.state == .complete }
        XCTAssertEqual(library.transfer.saveRequests.first?.entries, [entries[1]])
        XCTAssertEqual(library.transfer.saveRequests.first?.state, .complete)
        try await waitFor { library.hasManagedCopy(entries[1].track) }
        XCTAssertFalse(files.hasFile(entries[1]))
        XCTAssertTrue(library.hasManagedCopy(entries[1].track))
        library.removeLocalCopies([entries[0].track])
        try await waitFor { !library.hasManagedCopy(entries[0].track) }
        XCTAssertFalse(library.hasManagedCopy(entries[0].track))
        XCTAssertTrue(library.hasManagedCopy(entries[1].track))
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path))
        library.removeLocalCopies([entries[1].track])
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
    }

    func testDisconnectRetainsOnlySavedPlaybackAcrossRelaunch() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let config = configuration { request in
            XCTAssertEqual(request.url?.lastPathComponent, "catalog")
            return reply
        }
        let library = makeLibrary(localStore: files, hostConfiguration: config)
        _ = try await library.transfer.confirmHost(address, information: hostInformation(address))
        let entries = try XCTUnwrap(library.localCatalog?.entries)
        let entry = entries[0]
        try Data("abc".utf8).write(to: files.fileURL(entry))
        try files.database().saveAudioPin(entry)
        try await library.transfer.disconnectHost()
        XCTAssertNil(try files.database().hostConnection())
        let reopened = makeLibrary(localStore: files, hostConfiguration: configuration { _ in
            XCTFail("Contacted a forgotten host")
            throw URLError(.badURL)
        })
        await reopened.openSavedLocalLibrary()
        for current in [library, reopened] {
            XCTAssertEqual(current.localCatalog?.id, libraryID)
            XCTAssertTrue(current.transfer.retainsHostCatalog)
            current.transfer.refreshConnection()
            XCTAssertFalse(current.transfer.busy)
            let file = try await current.transfer.playbackFile(entry.track)
            XCTAssertEqual(try Data(contentsOf: file), Data("abc".utf8))
            do { _ = try await current.transfer.playbackFile(entries[1].track); XCTFail("Played unsaved track") }
            catch LocalMusicError.disconnected {}
        }
    }

    func testInvalidCandidatePreservesActivePlaybackAndConnection() async throws {
        let (catalog, _, _) = try fixture()
        let started = expectation(description: "A is downloading")
        let gate = HostResponseGate(started: started)
        let a = try HostAddress("https://first.example.test")
        let b = try HostAddress("https://second.example.test")
        let c = try HostAddress("https://third.example.test")
        let other = UUID().uuidString.lowercased()
        var mismatch = catalog
        mismatch.data = Data(String(decoding: catalog.data, as: UTF8.self).replacingOccurrences(of: libraryID, with: other).utf8)
        mismatch.headers["ETag"] = catalog.headers["ETag"]?.replacingOccurrences(of: libraryID, with: other)
        let files = store()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            if request.url?.host == b.host { throw URLError(.notConnectedToInternet) }
            if request.url?.host == c.host { return mismatch }
            return request.url?.lastPathComponent == "catalog" ? catalog : HostReply(data: Data("abc".utf8), gate: gate)
        })
        _ = try await transfer.confirmHost(a, information: hostInformation(a))
        let track = try XCTUnwrap(files.load()?.entries.first?.track)
        let playback = Task { try await transfer.playbackFile(track) }
        await fulfillment(of: [started], timeout: 3)
        defer { gate.release() }
        do { _ = try await transfer.confirmHost(b, information: hostInformation(b)); XCTFail("Accepted offline host") }
        catch let error as URLError { XCTAssertEqual(error.code, .notConnectedToInternet) }
        let result = try await transfer.confirmHost(c, information: hostInformation(c))
        XCTAssertEqual(result, .differentLibrary(other))
        XCTAssertNil(transfer.changedHostLibrary)
        XCTAssertTrue(transfer.connected)
        XCTAssertEqual(transfer.hostConnection?.address, a)
        gate.release()
        let file = try await playback.value
        XCTAssertEqual(try Data(contentsOf: file), Data("abc".utf8))
    }

    func testDownloadDestinationStaysReservedUntilPlaybackTakesTheFile() async throws {
        let (catalog, _, _) = try fixture()
        let started = expectation(description: "audio request held")
        let gate = HostResponseGate(started: started)
        let files = store()
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { request in
            request.url?.lastPathComponent == "catalog" ? catalog : HostReply(data: Data("abc".utf8), gate: gate)
        })
        let address = try HostAddress("https://first.example.test")
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let entry = try XCTUnwrap(files.load()?.entries.first)
        let playback = Task { try await transfer.playbackFile(entry.track) }
        await fulfillment(of: [started], timeout: 3)
        defer { gate.release() }
        let destination = transfer.playbackCache.store.fileURL(entry).resolvingSymlinksInPath().path
        XCTAssertTrue(transfer.playbackCache.protectedPaths.contains(destination))
        gate.release()
        let file = try await playback.value
        // Only the lease handed to the caller remains.
        XCTAssertEqual(transfer.playbackCache.protectedPaths, [file.resolvingSymlinksInPath().path])
        transfer.playbackCache.release(file)
        XCTAssertTrue(transfer.playbackCache.protectedPaths.isEmpty)
    }

    func testFirstConfirmationRejectsMismatchedCatalogWithoutRememberingHost() async throws {
        let (catalog, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://first.example.test")
        let info = hostInformation(address)
        let advertised = HostLibraryInfo(library: UUID().uuidString, name: info.name, host: info.host,
                                        hosts: info.hosts, role: info.role, marker: info.marker)
        let transfer = makeTransfer(store: files, hostConfiguration: configuration { _ in catalog })
        let result = try await transfer.confirmHost(address, information: advertised)
        XCTAssertEqual(result, .differentLibrary(libraryID))
        XCTAssertNil(try files.database().hostConnection())
        XCTAssertNil(transfer.hostConnection)
        XCTAssertFalse(transfer.connected)
    }

    func testCancellationAfterHostCommitPublishesScreenPlaylistsAndPlayback() async throws {
        let (catalog, _, _) = try fixture()
        let files = store()
        let a = try HostAddress("https://first.example.test")
        let b = try HostAddress("https://second.example.test")
        var second = catalog
        second.data = Data(String(decoding: catalog.data, as: UTF8.self)
            .replacingOccurrences(of: "Fixture playlist", with: "Second playlist")
            .replacingOccurrences(of: "track-a", with: "second-track").utf8)
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { request in
            if request.url?.host == a.host { return catalog }
            XCTAssertEqual(request.url?.host, b.host)
            return request.url?.lastPathComponent == "catalog" ? second : HostReply(data: Data("abc".utf8))
        })
        let transfer = library.transfer
        _ = try await transfer.confirmHost(a, information: hostInformation(a))
        let committed = expectation(description: "B committed before publication")
        let gate = HostResponseGate(started: committed)
        let switchHost = Task {
            try await transfer.confirmHost(b, information: hostInformation(b)) {
                await withCheckedContinuation { continuation in gate.hold { continuation.resume() } }
            }
        }
        await fulfillment(of: [committed], timeout: 3)
        XCTAssertEqual(try files.database().hostConnection()?.address, b)
        switchHost.cancel()
        transfer.cancel()
        gate.release()
        let result = try await switchHost.value
        XCTAssertEqual(result, .updated)
        XCTAssertEqual(transfer.hostConnection?.address, b)
        XCTAssertTrue(transfer.connected)
        XCTAssertEqual(library.playlists.map(\.name), ["Second playlist"])
        let track = try XCTUnwrap(library.tracks.first { $0.id == "second-track" })
        let file = try await transfer.playbackFile(track)
        XCTAssertEqual(try Data(contentsOf: file), Data("abc".utf8))
    }

    func testDisconnectDuringCommittedSwitchRetainsPublishedCatalog() async throws {
        let (catalog, _, _) = try fixture()
        let files = store()
        let a = try HostAddress("https://first.example.test")
        let b = try HostAddress("https://second.example.test")
        var second = catalog
        second.data = Data(String(decoding: catalog.data, as: UTF8.self)
            .replacingOccurrences(of: "track-a", with: "second-track").utf8)
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { request in
            request.url?.host == a.host ? catalog : second
        })
        let transfer = library.transfer
        _ = try await transfer.confirmHost(a, information: hostInformation(a))
        let committed = expectation(description: "switch committed")
        let cancelled = expectation(description: "disconnect cancelled the switch")
        let gate = HostResponseGate(started: committed)
        let switching = Task {
            try await transfer.confirmHost(b, information: hostInformation(b)) {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in gate.hold { continuation.resume() } }
                } onCancel: { cancelled.fulfill() }
            }
        }
        await fulfillment(of: [committed], timeout: 3)
        let disconnect = Task { try await transfer.disconnectHost() }
        await fulfillment(of: [cancelled], timeout: 3)
        gate.release()
        _ = try await switching.value
        do { try await disconnect.value } catch { XCTFail("Disconnect failed: \(error)") }
        let database = try files.database()
        XCTAssertNil(try database.hostConnection())
        XCTAssertNil(transfer.hostConnection)
        XCTAssertEqual(try database.retainedLibrary(at: b), libraryID)
        XCTAssertEqual(transfer.retainedHostLibrary, libraryID)
        let trackIDs = try XCTUnwrap(database.snapshot()).catalog.entries.map(\.track.id)
        XCTAssertTrue(trackIDs.contains("second-track"))
        XCTAssertEqual(library.tracks.map(\.id).sorted(), trackIDs.sorted())
    }

    func testCancelledSameHostRefreshPublishesCommittedVersion() async throws {
        let (catalog, _, _) = try fixture()
        let files = store()
        let address = try HostAddress("https://first.example.test")
        let nextMarker = "2.\(node).\(String(repeating: "b", count: 64))"
        var next = catalog
        next.headers["ETag"] = "W/\"\(libraryID).\(nextMarker)\""
        next.data = Data(String(decoding: catalog.data, as: UTF8.self)
            .replacingOccurrences(of: marker, with: nextMarker)
            .replacingOccurrences(of: "Fixture playlist", with: "Updated playlist").utf8)
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { request in
            request.value(forHTTPHeaderField: "If-None-Match") == nil ? catalog : next
        })
        let transfer = library.transfer
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let committed = expectation(description: "refresh committed")
        let gate = HostResponseGate(started: committed)
        let refresh = Task {
            try await transfer.confirmHost(address, information: hostInformation(address)) {
                await withCheckedContinuation { continuation in gate.hold { continuation.resume() } }
            }
        }
        await fulfillment(of: [committed], timeout: 3)
        XCTAssertEqual(try files.database().hostConnection()?.marker, nextMarker)
        transfer.cancel()
        gate.release()
        do {
            let result = try await refresh.value
            XCTAssertEqual(result, .updated)
        } catch { XCTFail("Committed refresh failed: \(error)") }
        XCTAssertEqual(transfer.hostConnection?.marker, nextMarker)
        XCTAssertTrue(transfer.connected)
        XCTAssertEqual(library.playlists.map(\.name), ["Updated playlist"])
    }

    func testConcurrentConfirmationWaitsForCommittedHostToPublish() async throws {
        let (catalog, _, _) = try fixture()
        let a = try HostAddress("https://first.example.test")
        let b = try HostAddress("https://second.example.test")
        let early = expectation(description: "second GET before first confirmation can publish")
        early.isInverted = true
        let lock = NSLock()
        var holding = true
        let transfer = makeTransfer(store: store(), hostConfiguration: configuration { request in
            if request.url?.host == b.host, lock.withLock({ holding }) { early.fulfill() }
            return catalog
        })
        let committed = expectation(description: "first commit")
        let cancelled = expectation(description: "second confirmation supersedes first")
        let gate = HostResponseGate(started: committed)
        let first = Task {
            try await transfer.confirmHost(a, information: hostInformation(a)) {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in gate.hold { continuation.resume() } }
                } onCancel: { cancelled.fulfill() }
            }
        }
        await fulfillment(of: [committed], timeout: 3)
        let second = Task { try await transfer.confirmHost(b, information: hostInformation(b)) }
        await fulfillment(of: [cancelled], timeout: 3)
        await fulfillment(of: [early], timeout: 0.3)
        lock.withLock { holding = false }
        gate.release()
        _ = try await first.value
        _ = try await second.value
        XCTAssertEqual(transfer.hostConnection?.address, b)
    }

    func testNewLinkCancelsHeldConfirmationBeforeConfirmingLatestLink() async throws {
        let (catalog, _, _) = try fixture()
        let info = try informationReply(library: libraryID)
        let started = expectation(description: "first confirmation")
        let cancelled = expectation(description: "superseded catalog GET")
        let gate = HostResponseGate(started: started, cancelled: cancelled)
        let a = try HostAddress("https://first.example.test")
        let b = try HostAddress("https://second.example.test")
        let transfer = makeTransfer(store: store(), hostConfiguration: configuration { request in
            if request.url?.lastPathComponent == "library" { return info }
            return request.url?.host == a.host ? HostReply(gate: gate) : catalog
        })
        let flow = HostConnectionFlow()
        await flow.read(.text(a.displayName), using: transfer)
        let confirming = Task { await flow.confirm(using: transfer) }
        await fulfillment(of: [started], timeout: 3)
        let link = try XCTUnwrap(URL(string: "syncstr://open?host=https%3A%2F%2Fsecond.example.test"))
        await flow.read(.link(link), using: transfer)
        await fulfillment(of: [cancelled], timeout: 3)
        gate.release()
        await confirming.value
        guard case .confirmation(let address, _) = flow.phase else { return XCTFail("Latest link lost") }
        XCTAssertEqual(address, b)
        await flow.confirm(using: transfer)
        guard case .connected = flow.phase else { return XCTFail("Latest confirmation failed") }
        XCTAssertEqual(transfer.hostConnection?.address, b)
    }

    func testMissingArtworkDoesNotScheduleAnotherGET() async throws {
        let (catalog, id, _) = try fixture()
        let address = try HostAddress("https://first.example.test")
        let missing = expectation(description: "missing artwork requested")
        let retry = expectation(description: "repeated missing artwork GET")
        retry.isInverted = true
        var first = true
        let transfer = makeTransfer(store: store(), hostConfiguration: configuration { request in
            if request.url?.lastPathComponent == "catalog" { return catalog }
            if first { first = false; missing.fulfill() } else { retry.fulfill() }
            return HostReply(status: 404)
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        transfer.requestHostArtwork(id) { _, _ in XCTFail("Published missing artwork") }
        await fulfillment(of: [missing], timeout: 3)
        await fulfillment(of: [retry], timeout: 2.5)
    }

    func testChangingAddressForSameLibraryCancelsPlaybackGET() async throws {
        let (reply, _, _) = try fixture()
        let started = expectation(description: "playback GET at old address")
        let cancelled = expectation(description: "playback GET cancelled")
        let gate = HostResponseGate(started: started, cancelled: cancelled)
        let config = configuration { $0.url?.lastPathComponent == "catalog" ? reply : HostReply(gate: gate) }
        let files = store()
        let transfer = makeTransfer(store: files, hostConfiguration: config)
        let a = try HostAddress("https://first.example.test")
        let b = try HostAddress("https://second.example.test")
        _ = try await transfer.confirmHost(a, information: hostInformation(a))
        let track = try XCTUnwrap(files.load()?.entries.first?.track)
        let task = Task { try await transfer.playbackFile(track) }
        await fulfillment(of: [started], timeout: 3)
        _ = try await transfer.confirmHost(b, information: hostInformation(b))
        await fulfillment(of: [cancelled], timeout: 3)
        task.cancel()
        do { _ = try await task.value; XCTFail("Played old host's response") } catch {}
    }

    func testLibraryHeaderTriggersRefreshAfterFailedStartupRefresh() async throws {
        var (reply, _, _) = try fixture()
        reply.headers["Syncstr-Switch"] = "1.first"
        let files = store()
        let address = try HostAddress("https://confirmed.example.test")
        let first = makeTransfer(store: files, hostConfiguration: configuration { _ in reply })
        _ = try await first.confirmHost(address, information: hostInformation(address))
        let refreshed = expectation(description: "refresh after changed library header")
        let host = ["id": node, "address": address.origin.absoluteString]
        let info = try JSONSerialization.data(withJSONObject: ["library": libraryID, "name": "Fixture", "role": "primary",
            "marker": marker, "hosts": [host], "host": host] as [String: Any])
        var firstRequest = true
        let config = configuration { request in
            if request.url?.lastPathComponent == "library" { return HostReply(headers: ["Syncstr-Switch": "2.second"], data: info) }
            if firstRequest { firstRequest = false; throw URLError(.notConnectedToInternet) }
            refreshed.fulfill()
            return HostReply(status: 304, headers: ["Syncstr-Switch": "2.second"])
        }
        let reopened = makeTransfer(store: files, hostConfiguration: config)
        await reopened.restoreHost()
        do { _ = try await reopened.refreshHost(); XCTFail("Startup request succeeded") } catch is URLError {}
        _ = try await reopened.libraryInformation(at: address)
        await fulfillment(of: [refreshed], timeout: 3)
    }

    func testActivationDuringCommittedConfirmationDrainsOneRefresh() async throws {
        let (reply, _, _) = try fixture()
        let refreshed = expectation(description: "one conditional request after confirmation")
        let transfer = makeTransfer(store: store(), hostConfiguration: configuration { request in
            if request.value(forHTTPHeaderField: "If-None-Match") != nil {
                refreshed.fulfill()
                return HostReply(status: 304)
            }
            return reply
        })
        let first = try HostAddress("https://first.example.test")
        let second = try HostAddress("https://second.example.test")
        _ = try await transfer.confirmHost(first, information: hostInformation(first))
        let committed = expectation(description: "second host committed")
        let gate = HostResponseGate(started: committed)
        let confirmation = Task {
            try await transfer.confirmHost(second, information: hostInformation(second)) {
                await withCheckedContinuation { continuation in gate.hold { continuation.resume() } }
            }
        }
        await fulfillment(of: [committed], timeout: 3)
        let messages = transfer.$status.compactMap { $0 }.sink { XCTFail("Unexpected refresh error: \($0)") }
        transfer.cancel()
        transfer.refreshConnection()
        transfer.refreshConnection()
        gate.release()
        _ = try await confirmation.value
        await fulfillment(of: [refreshed], timeout: 3)
        messages.cancel()
        XCTAssertNil(transfer.status)
        XCTAssertEqual(transfer.hostConnection?.address, second)
    }

    func testBackgroundAfterDisconnectCommitPublishesRetainedLibrary() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { _ in reply })
        let transfer = library.transfer
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let committed = expectation(description: "host deleted")
        let gate = HostResponseGate(started: committed)
        let disconnect = Task {
            try await transfer.disconnectHost {
                await withCheckedContinuation { continuation in gate.hold { continuation.resume() } }
            }
        }
        await fulfillment(of: [committed], timeout: 3)
        XCTAssertNil(try files.database().hostConnection())
        transfer.cancel()
        disconnect.cancel()
        gate.release()
        do { try await disconnect.value } catch { XCTFail("Committed disconnect failed: \(error)") }
        XCTAssertNil(transfer.hostConnection)
        XCTAssertEqual(transfer.retainedHostLibrary, libraryID)
        XCTAssertEqual(library.localCatalog?.id, libraryID)
    }

    func testCancelledAutomaticRefreshKeepsConnectedStatus() async throws {
        let (reply, _, _) = try fixture()
        let address = try HostAddress("https://confirmed.example.test")
        let transfer = makeTransfer(store: store(), hostConfiguration: configuration { request in
            if request.value(forHTTPHeaderField: "If-None-Match") != nil { throw URLError(.cancelled) }
            return reply
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let finished = expectation(description: "automatic refresh ended")
        let idle = transfer.$busy.dropFirst().filter { !$0 }.first().sink { _ in finished.fulfill() }
        let messages = transfer.$status.compactMap { $0 }.sink { XCTFail("Reported cancellation: \($0)") }
        transfer.refreshConnection()
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertTrue(transfer.connected)
        XCTAssertNil(transfer.status)
        withExtendedLifetime((idle, messages)) {}
    }

    func testURLCancellationDuringConfirmationRestoresPrompt() async throws {
        let info = try informationReply(library: libraryID)
        let transfer = makeTransfer(store: store(), hostConfiguration: configuration { request in
            if request.url?.lastPathComponent == "library" { return info }
            throw URLError(.cancelled)
        })
        let flow = HostConnectionFlow()
        await flow.read(.text("confirmed.example.test"), using: transfer)
        await flow.confirm(using: transfer)
        guard case .confirmation = flow.phase else { return XCTFail("Cancelled confirmation lost its prompt") }
    }

    func testReconfirmationStoresAdvertisedHostsEvenWithUnchangedCatalog() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let config = configuration { $0.value(forHTTPHeaderField: "If-None-Match") == nil ? reply : HostReply(status: 304) }
        let transfer = makeTransfer(store: files, hostConfiguration: config)
        let address = try HostAddress("https://confirmed.example.test")
        let first = hostInformation(address)
        _ = try await transfer.confirmHost(address, information: first)
        let mirror = HostLibraryInfo.Host(id: "second", address: "https://mirror.example.test", role: "mirror")
        let next = HostLibraryInfo(library: libraryID, name: first.name, host: first.host, hosts: [first.host, mirror], role: first.role, marker: marker)
        _ = try await transfer.confirmHost(address, information: next)
        XCTAssertEqual(try files.database().hostConnection()?.hosts, next.hosts)
        XCTAssertEqual(transfer.hostConnection?.hosts, next.hosts)
    }

    func testUnreachableHostEndsPlaybackAndLeavesSaveWaiting() async throws {
        let bytes = Data("def".utf8)
        let (reply, _, _) = try fixture(secondHash: LocalMusicStore.digest(bytes))
        let files = store()
        var fetches = 0
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { request in
            if request.url?.lastPathComponent == "catalog" { return reply }
            fetches += 1
            throw URLError(.cannotConnectToHost)
        })
        let transfer = library.transfer
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let entries = try XCTUnwrap(library.localCatalog?.entries)
        let failed = expectation(description: "playback failed")
        let playback = library.$playbackFailure.compactMap { $0 }.first().sink { _ in failed.fulfill() }
        library.play(entries[0].track)
        await fulfillment(of: [failed], timeout: 15)
        XCTAssertFalse(library.loading)
        XCTAssertEqual(fetches, 1)
        playback.cancel()
        library.pause()

        let cache = transfer.playbackCache.store
        try cache.prepare()
        try bytes.write(to: cache.fileURL(entries[1]))
        let waiting = expectation(description: "save processed later cached track")
        let saves = transfer.$saveRequests.filter { $0.first?.state == .waiting && $0.first?.completed.isEmpty == false }
            .first().sink { _ in waiting.fulfill() }
        await transfer.requestSave(entries.map(\.track), scope: "album")
        await fulfillment(of: [waiting], timeout: 15)
        XCTAssertEqual(transfer.saveRequests.first?.completed, [entries[1].trackSaveIdentity])
        XCTAssertTrue(try files.database().hasAudioPin(entries[1]))
        XCTAssertEqual(fetches, 2)
        transfer.stopSaveWorker()
        saves.cancel()
    }

    func testStoredHostPublishesBeforeInventoryAndHashesChangesOffMain() async throws {
        let (reply, _, _) = try fixture()
        var files = store()
        let config = configuration { _ in reply }
        let address = try HostAddress("https://confirmed.example.test")
        let initial = makeLibrary(localStore: files, hostConfiguration: config)
        _ = try await initial.transfer.confirmHost(address, information: hostInformation(address))
        await initial.inventoryTask?.value
        let entry = try XCTUnwrap(initial.localCatalog?.entries.first)
        let url = files.fileURL(entry)
        try Data("abc".utf8).write(to: url)
        try files.database().saveAudioPin(entry)
        let published = expectation(description: "catalog published")
        let hashed = expectation(description: "legacy pin verified")
        let changed = expectation(description: "modified file verified")
        files.inventoryDigest = { url in
            XCTAssertFalse(Thread.isMainThread)
            let digest = try LocalMusicStore.digest(file: url)
            if digest == entry.sha256 { hashed.fulfill() } else { changed.fulfill() }
            return digest
        }
        let reopened = makeLibrary(localStore: files, hostConfiguration: config)
        let observation = reopened.$tracks.filter { !$0.isEmpty }.first().sink { _ in published.fulfill() }
        await reopened.transfer.restoreHost()
        await fulfillment(of: [published, hashed], timeout: 15, enforceOrder: true)
        observation.cancel()
        try Data("bad".utf8).write(to: url, options: .atomic)
        reopened.refreshLocalFiles()
        await fulfillment(of: [changed], timeout: 15)
        await reopened.inventoryTask?.value
        XCTAssertFalse(reopened.hasManagedCopy(entry.track))
    }

    func testImportedHostFileNeedsNoInventoryHashOnReopen() async throws {
        var files = store()
        let entry = LocalEntry(track: Track(id: "track", title: "Fixture", artist: "Fixture", suffix: "wav", size: 3), sha256: audioSHA256)
        try files.prepare()
        let temporary = files.root.appendingPathComponent("incoming")
        try Data("abc".utf8).write(to: temporary)
        try files.importFile(temporary, entry: entry, host: true)
        try files.database().saveAudioPin(entry)
        files = LocalMusicStore(root: files.root)
        files.inventoryDigest = { _ in XCTFail("Re-read unchanged saved audio"); return "" }
        let catalog = LocalCatalog(id: libraryID, name: "Fixture", entries: [entry], source: .host)
        let url = files.fileURL(entry)
        let saved = try await CatalogStorage.shared.savedHostFiles(in: catalog, store: files)
        XCTAssertEqual(saved[entry.track.id], url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data("bad".utf8))
        try handle.close()
        XCTAssertNil(try files.verifiedFile(entry, host: true))
    }

    func testUnreachableAudioFailsWithoutRetry() async throws {
        let address = try HostAddress("https://confirmed.example.test")
        for code: URLError.Code in [.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet,
                                    .timedOut, .networkConnectionLost] {
            var requests = 0
            let client = HostAPIClient(address: address, configuration: configuration { request in
                requests += 1
                XCTAssertEqual(request.timeoutInterval, 60)
                guard requests == 1 else { throw URLError(.badURL) }
                throw URLError(code)
            }, retrySleep: { _ in XCTFail("Waited to retry an unreachable host") })
            defer { client.stop() }
            do { _ = try await client.audio(sha256: audioSHA256); XCTFail("Unexpected audio") }
            catch { XCTAssertEqual((error as? URLError)?.code, code) }
            XCTAssertEqual(requests, 1)
        }
    }

    private actor RetryWaits {
        var delays: [Duration] = []
        func record(_ delay: Duration) { delays.append(delay) }
    }

    func testResumeRangeFailureRestartsOnlyOnce() async throws {
        let client = HostAPIClient(address: try HostAddress("https://confirmed.example.test"), retrySleep: { _ in })
        defer { client.stop() }
        var offsets: [Data?] = []
        let resume = Data([1])
        do {
            _ = try await client.retryAudioDownload { data in
                offsets.append(data)
                guard offsets.count <= 4 else { throw URLError(.badURL) }
                if data != nil { throw HostAPIError.status(416) }
                throw InterruptedAudioDownload(error: URLError(.networkConnectionLost), resumeData: resume, bytesHeld: 10)
            }
            XCTFail("Unexpected audio")
        } catch { XCTAssertEqual(error as? HostAPIError, .status(416)) }
        XCTAssertEqual(offsets, [nil, resume, nil, resume])
    }

    func testLongRetryAfterFailsImmediately() async throws {
        let waits = RetryWaits()
        let client = HostAPIClient(address: try HostAddress("https://confirmed.example.test"), retrySleep: { await waits.record($0) })
        defer { client.stop() }
        var attempts = 0
        do {
            _ = try await client.retryAudioDownload { _ in
                attempts += 1
                throw HostAPIError.rateLimited(301)
            }
            XCTFail("Unexpected audio")
        } catch { XCTAssertEqual(error as? HostAPIError, .rateLimited(301)) }
        XCTAssertEqual(attempts, 1)
        let delays = await waits.delays
        XCTAssertTrue(delays.isEmpty)
    }

    func testRateLimitStartsFreshProgressAccounting() async throws {
        let client = HostAPIClient(address: try HostAddress("https://confirmed.example.test"), retrySleep: { _ in })
        defer { client.stop() }
        let file = store().root
        let offsets: [Int64?] = [100, 100, 100, nil, 0, 20, 40, 60]
        var step = 0
        let result = try await client.retryAudioDownload { resume in
            XCTAssertEqual(resume == nil, step == 0 || step == 4)
            guard step < offsets.count else { return file }
            defer { step += 1 }
            guard let bytes = offsets[step] else { throw HostAPIError.rateLimited(1) }
            throw InterruptedAudioDownload(error: URLError(.networkConnectionLost), resumeData: Data([1]), bytesHeld: bytes)
        }
        XCTAssertEqual(result, file)
    }

    private final class ManualClock: @unchecked Sendable {
        let start = ContinuousClock.now
        private let lock = NSLock()
        private var elapsed = Duration.zero
        private var expected: [(Duration, XCTestExpectation)] = []
        private var sleepers: [(Duration, AsyncStream<Void>.Continuation)] = []

        var now: ContinuousClock.Instant { lock.withLock { start + elapsed } }
        var gate: HostAudioGate { HostAudioGate(now: { self.now }, sleepUntil: sleep) }

        func expectSleep(until seconds: Int) -> XCTestExpectation {
            let event = XCTestExpectation(description: "sleep until virtual second \(seconds)")
            lock.withLock { expected.append((.seconds(seconds), event)) }
            return event
        }

        private func sleep(until deadline: ContinuousClock.Instant) async throws {
            let (stream, wake) = AsyncStream<Void>.makeStream()
            try lock.withLock {
                guard !expected.isEmpty else {
                    XCTFail("Unexpected sleep until \(start.duration(to: deadline))")
                    throw CancellationError()
                }
                let (offset, event) = expected.removeFirst()
                guard start.duration(to: deadline) == offset else {
                    event.fulfill()
                    XCTFail("Expected sleep until \(offset), got \(start.duration(to: deadline))")
                    throw CancellationError()
                }
                if deadline > start + elapsed { sleepers.append((start.duration(to: deadline), wake)) }
                else { wake.finish() }
                event.fulfill()
            }
            for await _ in stream {}
            try Task.checkCancellation()
        }

        func advance(to seconds: Int) {
            lock.withLock {
                elapsed = .seconds(seconds)
                sleepers.removeAll { offset, wake in
                    if offset > elapsed { return false }
                    wake.finish()
                    return true
                }
            }
        }
    }

    func testSaveRequestsShareHostRetryAfter() async throws {
        let (reply, _, _) = try fixture()
        var fetches = 0
        let files = store()
        let clock = ManualClock()
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { request in
            if request.url?.lastPathComponent == "catalog" { return reply }
            fetches += 1
            if fetches > 1 { return HostReply(data: Data("abc".utf8)) }
            return HostReply(status: 429, headers: ["Retry-After": "3600"])
        })
        let transfer = library.transfer
        transfer.hostAudioGate = clock.gate
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let entries = try XCTUnwrap(library.localCatalog?.entries)
        let first = clock.expectSleep(until: 300)
        await transfer.requestSave([entries[0].track], scope: "first")
        await fulfillment(of: [first], timeout: 15)
        let cancelled = try XCTUnwrap(transfer.saveRetry)
        let second = clock.expectSleep(until: 300)
        await transfer.requestSave([entries[1].track], scope: "second")
        await cancelled.value
        XCTAssertTrue(cancelled.isCancelled)
        await fulfillment(of: [second], timeout: 15)
        clock.advance(to: 299)
        XCTAssertEqual(transfer.saveRequests.map(\.state), [.waiting, .waiting])
        XCTAssertEqual(fetches, 1)
        let retry = try XCTUnwrap(transfer.saveRetry)
        clock.advance(to: 300)
        await retry.value
        try await waitFor { transfer.saveRequests.map(\.state) == [.complete, .complete] }
        XCTAssertEqual(fetches, 2)
        XCTAssertEqual(transfer.saveRequests.map(\.state), [.complete, .complete])
    }

    func testWorkerRetryIntervalDoesNotExtendFiveSecondHostDeadline() async throws {
        let (reply, _, _) = try fixture()
        var fetches = 0
        let clock = ManualClock()
        let library = makeLibrary(localStore: store(), hostConfiguration: configuration { request in
            if request.url?.lastPathComponent == "catalog" { return reply }
            fetches += 1
            return HostReply(status: 429, headers: ["Retry-After": fetches == 3 ? "5" : "0"])
        })
        let transfer = library.transfer
        transfer.hostAudioGate = clock.gate
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let track = try XCTUnwrap(library.tracks.first)
        let first = clock.expectSleep(until: 2)
        await transfer.requestSave([track], scope: "album")
        await fulfillment(of: [first], timeout: 15)
        let second = clock.expectSleep(until: 6)
        clock.advance(to: 2)
        await fulfillment(of: [second], timeout: 15)
        let waiting = clock.expectSleep(until: 21)
        clock.advance(to: 6)
        await fulfillment(of: [waiting], timeout: 15)
        XCTAssertEqual(transfer.hostAudioGate.deadline(for: address.origin), clock.start + .seconds(11))
        let retry = try XCTUnwrap(transfer.saveRetry)
        transfer.cancelSave(try XCTUnwrap(transfer.saveRequests.first))
        await retry.value
        clock.advance(to: 21)
        XCTAssertNil(transfer.saveWorker)
        XCTAssertEqual(transfer.saveRequests.first?.state, .cancelled)
        XCTAssertEqual(fetches, 3)
    }

    func testHostRepublishPreservesSavedStateAndPendingPlaybackCheck() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { _ in reply })
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await library.transfer.confirmHost(address, information: hostInformation(address))
        await library.inventoryTask?.value
        let catalog = try XCTUnwrap(library.localCatalog)
        let entry = try XCTUnwrap(catalog.entries.first)
        let url = files.fileURL(entry)
        try Data("abc".utf8).write(to: url)
        try files.database().saveAudioPin(entry)
        library.refreshLocalFiles()
        try await waitFor { library.hasManagedCopy(entry.track) }
        XCTAssertTrue(library.hasManagedCopy(entry.track))
        library.current = entry.track
        library.playing = true
        try FileManager.default.removeItem(at: url)
        library.transfer.onSaved?()
        try library.transfer.onCatalog?(PreparedLocalCatalog(catalog, store: files))
        XCTAssertTrue(library.canRemoveLocalCopy(entry.track))
        try await waitFor { !library.hasManagedCopy(entry.track) }
        XCTAssertFalse(library.hasManagedCopy(entry.track))
        XCTAssertFalse(library.playing)
    }

    func testPlaybackFromTheCacheGoesOnWhenTheSavedCopyGoes() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { _ in reply })
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await library.transfer.confirmHost(address, information: hostInformation(address))
        await library.inventoryTask?.value
        let entry = try XCTUnwrap(library.localCatalog?.entries.first)
        let url = files.fileURL(entry)
        try Data("abc".utf8).write(to: url)
        try files.database().saveAudioPin(entry)
        library.refreshLocalFiles()
        try await waitFor { library.hasManagedCopy(entry.track) }
        library.current = entry.track
        library.playing = true
        // The player opened the cache copy before the track was saved.
        library.transfer.playbackCache.protectedURL = library.transfer.playbackCache.store.fileURL(entry)
        library.transfer.onSaved?()
        try FileManager.default.removeItem(at: url)
        library.refreshLocalFiles()
        try await waitFor { !library.hasManagedCopy(entry.track) }
        await library.inventoryTask?.value
        XCTAssertTrue(library.playing)
    }

    func testPlaybackOfASavedFileGoesOnWhenAnotherSaveStillHoldsItsAudio() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { _ in reply })
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await library.transfer.confirmHost(address, information: hostInformation(address))
        await library.inventoryTask?.value
        let entry = try XCTUnwrap(library.localCatalog?.entries.first)
        let url = files.fileURL(entry)
        try Data("abc".utf8).write(to: url)
        try files.database().saveAudioPin(entry)
        // Another track saved the same audio, so its file stays when this track's pin goes.
        try files.database().saveAudioPin(LocalEntry(track: Track(id: "track-other", title: "Other", artist: "Artist", suffix: "wav", size: 3),
                                                     sha256: entry.sha256, artwork: nil))
        library.refreshLocalFiles()
        try await waitFor { library.hasManagedCopy(entry.track) }
        library.current = entry.track
        library.playing = true
        library.transfer.playbackCache.protectedURL = url
        library.removeLocalCopies([entry.track])
        try await waitFor { library.pendingLocalCopyRemovals.isEmpty && !library.hasManagedCopy(entry.track) }
        await library.inventoryTask?.value
        XCTAssertTrue(library.playing)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(try files.database().hasAudioPin(entry))
    }

    func testPlaybackOfASavedFileStopsWhenTheFileGoes() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { _ in reply })
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await library.transfer.confirmHost(address, information: hostInformation(address))
        await library.inventoryTask?.value
        let entry = try XCTUnwrap(library.localCatalog?.entries.first)
        let url = files.fileURL(entry)
        try Data("abc".utf8).write(to: url)
        try files.database().saveAudioPin(entry)
        library.refreshLocalFiles()
        try await waitFor { library.hasManagedCopy(entry.track) }
        library.current = entry.track
        library.playing = true
        library.transfer.playbackCache.protectedURL = url
        library.transfer.onSaved?()
        try FileManager.default.removeItem(at: url)
        try files.database().removeAudioPin(SavedAudioPin(track: entry.track.id, hash: entry.sha256))
        library.refreshLocalFiles()
        try await waitFor { !library.hasManagedCopy(entry.track) }
        await library.inventoryTask?.value
        XCTAssertFalse(library.playing)
    }

    func testReselectingTrackPreservesNewPlaybackDuringInventory() async throws {
        let (reply, _, _) = try fixture()
        let held = HostResponseGate(started: expectation(description: "new playback requested audio"))
        let files = store()
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { request in
            request.url?.lastPathComponent == "catalog" ? reply : HostReply(data: Data("abc".utf8), gate: held)
        })
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await library.transfer.confirmHost(address, information: hostInformation(address))
        let entry = try XCTUnwrap(library.localCatalog?.entries.first)
        try Data("abc".utf8).write(to: files.fileURL(entry))
        try files.database().saveAudioPin(entry)
        library.refreshLocalFiles()
        try await waitFor { library.hasManagedCopy(entry.track) }
        XCTAssertTrue(library.hasManagedCopy(entry.track))
        library.current = entry.track
        library.playing = true
        try FileManager.default.removeItem(at: files.fileURL(entry))
        library.transfer.onSaved?()
        library.play(entry.track)
        library.transfer.onSaved?() // Track B finished saving before A's inventory check.
        try await waitFor { !library.hasManagedCopy(entry.track) }
        XCTAssertFalse(library.hasManagedCopy(entry.track))
        XCTAssertTrue(library.loading)
        if library.loading { await fulfillment(of: [held.started], timeout: 15) }
        library.pause()
        held.release()
    }

    func testInventoryKeepsSavedCopyWhenRecordWriteFails() async throws {
        let (reply, _, _) = try fixture()
        var files = store()
        files.inventoryDigest = { url in
            let bytes = try Data(contentsOf: url)
            if bytes == Data("err".utf8) { throw CocoaError(.fileReadUnknown) }
            return LocalMusicStore.digest(bytes)
        }
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { _ in reply })
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await library.transfer.confirmHost(address, information: hostInformation(address))
        await library.inventoryTask?.value
        let entry = try XCTUnwrap(library.localCatalog?.entries.first)
        try Data("abc".utf8).write(to: files.fileURL(entry))
        try files.database().saveAudioPin(entry)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(files.root.appendingPathComponent("catalog.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = "CREATE TRIGGER reject_record BEFORE INSERT ON verified_audio_files BEGIN SELECT RAISE(FAIL, 'fixture'); END"
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        library.refreshLocalFiles()
        try await waitFor { library.hasManagedCopy(entry.track) }
        XCTAssertTrue(library.hasManagedCopy(entry.track))
        library.current = entry.track
        library.playing = true
        try Data("err".utf8).write(to: files.fileURL(entry), options: .atomic)
        library.transfer.onSaved?()
        await library.inventoryTask?.value
        XCTAssertTrue(library.hasManagedCopy(entry.track))
        XCTAssertTrue(library.playing)
        try FileManager.default.removeItem(at: files.fileURL(entry))
        library.refreshLocalFiles()
        try await waitFor { !library.hasManagedCopy(entry.track) }
        XCTAssertFalse(library.hasManagedCopy(entry.track))
        XCTAssertFalse(library.playing)
    }

    func testSaveRestartWaitsForOrdinaryRetryAfter() async throws {
        try await checkSharedDeadline()
    }

    private func checkSharedDeadline() async throws {
        let bytes = Data("def".utf8)
        let hash = LocalMusicStore.digest(bytes)
        let (reply, _, _) = try fixture(secondHash: hash)
        let files = store()
        let clock = ManualClock()
        var fetches = 0
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { request in
            let path = request.url?.lastPathComponent
            if path == "catalog" { return reply }
            fetches += 1
            if fetches == 1 { return HostReply(status: 429, headers: ["Retry-After": "5"]) }
            XCTAssertEqual(clock.now, clock.start + .seconds(5))
            return HostReply(data: path == hash ? bytes : Data("abc".utf8))
        })
        let transfer = library.transfer
        transfer.hostAudioGate = clock.gate
        transfer.saveRetryInterval = .seconds(3)
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let entries = try XCTUnwrap(library.localCatalog?.entries)
        let limited = clock.expectSleep(until: 5)
        await transfer.requestSave([entries[0].track], scope: "first")
        await fulfillment(of: [limited], timeout: 15)
        let worker = try XCTUnwrap(transfer.saveWorker)
        let waiting = clock.expectSleep(until: 5)
        let completed = expectation(description: "second track saved")
        let observation = transfer.$saveRequests.filter { $0.contains { $0.id == "second" && $0.state == .complete } }
            .first().sink { _ in completed.fulfill() }
        await transfer.requestSave([entries[1].track], scope: "second")
        await fulfillment(of: [waiting], timeout: 15)
        await worker.value
        XCTAssertTrue(worker.isCancelled)
        clock.advance(to: 4)
        XCTAssertEqual(fetches, 1)
        clock.advance(to: 5)
        await fulfillment(of: [completed], timeout: 15)
        observation.cancel()
        XCTAssertTrue(try files.database().hasAudioPin(entries[1]))
    }

    func testPlaybackRejectsLongGateAndWaitsForShortRemainder() async throws {
        try await checkInteractiveDeadline()
    }

    private func checkInteractiveDeadline() async throws {
        let bytes = Data("def".utf8)
        let hash = LocalMusicStore.digest(bytes)
        let (reply, _, _) = try fixture(secondHash: hash)
        let clock = ManualClock()
        var requests: [String] = []
        let files = store()
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { request in
            let path = request.url!.lastPathComponent
            if path == "catalog" { return reply }
            requests.append(path)
            if path == hash {
                XCTAssertEqual(clock.now, clock.start + .seconds(300))
                return HostReply(data: bytes)
            }
            return HostReply(status: 429, headers: ["Retry-After": "3600"])
        })
        let transfer = library.transfer
        transfer.hostAudioGate = clock.gate
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let entries = try XCTUnwrap(library.localCatalog?.entries)
        func acquire() async throws {
            _ = try await transfer.playbackFile(entries[1].track)
        }
        do {
            _ = try await transfer.playbackFile(entries[0].track)
            XCTFail("Expected HTTP 429")
        } catch { XCTAssertEqual(error as? HostAPIError, .rateLimited(3600)) }
        XCTAssertEqual(transfer.hostAudioGate.deadline(for: address.origin), clock.start + .seconds(300))
        clock.advance(to: 289)
        do {
            try await acquire()
            XCTFail("Expected HTTP 429")
        } catch { XCTAssertEqual(error as? HostAPIError, .rateLimited(11)) }
        XCTAssertEqual(requests, [audioSHA256])
        clock.advance(to: 290)
        let sleeping = clock.expectSleep(until: 300)
        let short = Task { try await acquire() }
        await fulfillment(of: [sleeping], timeout: 15)
        clock.advance(to: 299)
        XCTAssertEqual(requests, [audioSHA256])
        clock.advance(to: 300)
        try await short.value
        XCTAssertEqual(requests, [audioSHA256, hash])
    }

    func testChangedHashClearsSavedStateBeforeInventory() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { _ in reply })
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await library.transfer.confirmHost(address, information: hostInformation(address))
        var catalog = try XCTUnwrap(library.localCatalog)
        let entry = catalog.entries[0]
        try Data("abc".utf8).write(to: files.fileURL(entry))
        try files.database().saveAudioPin(entry)
        library.refreshLocalFiles()
        try await waitFor { library.canRemoveLocalCopy(entry.track) }
        XCTAssertTrue(library.canRemoveLocalCopy(entry.track))
        catalog.entries[0].sha256 = LocalMusicStore.digest(Data("def".utf8))
        try library.transfer.onCatalog?(PreparedLocalCatalog(catalog, store: files))
        XCTAssertFalse(library.canRemoveLocalCopy(entry.track))
    }

    func testAlternatingRateLimitsRequireOverallProgress() async throws {
        let client = HostAPIClient(address: try HostAddress("https://confirmed.example.test"), retrySleep: { _ in })
        defer { client.stop() }
        for progressing in [false, true] {
            var attempt = 0
            let destination = store().root
            do {
                let file = try await client.retryAudioDownload { resume in
                    attempt += 1
                    if attempt > 20 { return destination }
                    if resume != nil { throw HostAPIError.rateLimited(0) }
                    throw InterruptedAudioDownload(error: URLError(.networkConnectionLost), resumeData: Data([1]),
                                                   bytesHeld: progressing ? Int64(attempt * 100) : 100)
                }
                XCTAssertTrue(progressing, "Stalled transfer exhausted the fixture")
                XCTAssertEqual(file, destination)
            } catch {
                XCTAssertFalse(progressing)
                XCTAssertEqual(error as? HostAPIError, .rateLimited(0))
                XCTAssertLessThan(attempt, 20)
            }
        }
    }

    func testInventoryAttributeAndVerificationCacheErrors() throws {
        let files = store()
        let entry = LocalEntry(track: Track(id: "track", title: "Fixture", artist: "Fixture", suffix: "wav", size: 3), sha256: audioSHA256)
        let database = try files.database()
        let url = files.fileURL(entry)
        try Data("abc".utf8).write(to: url)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(files.root.appendingPathComponent("catalog.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "DROP TABLE verified_audio_files", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(try files.verifiedFile(entry, host: true, inventory: database), url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: files.root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: files.root.path) }
        XCTAssertThrowsError(try files.verifiedFile(entry, host: true, inventory: database))
    }

    private func save(_ entry: LocalEntry, with transfer: LocalTransfer) async throws {
        await transfer.requestSave([entry.track], scope: "track")
        try await waitFor {
            guard let state = transfer.saveRequests.first(where: { $0.id == "track" })?.state else { return false }
            return state == .complete || state == .failed
        }
    }

    func testStoppingAcquisitionBeforeCacheLookupAllowsTrimToFinish() async throws {
        let (reply, _, _) = try fixture()
        let library = makeLibrary(localStore: store(), hostConfiguration: configuration { _ in reply })
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await library.transfer.confirmHost(address, information: hostInformation(address))
        let track = try XCTUnwrap(library.localCatalog?.entries.first?.track)
        let cache = PausedPlaybackCache(root: library.transfer.playbackCache.store.root)
        library.transfer.playbackCache = cache
        let checking = expectation(description: "acquisition reached cache after checking pin")
        let resume = expectation(description: "library stopped")
        cache.beforeLookup = {
            checking.fulfill()
            await self.fulfillment(of: [resume], timeout: 5)
        }
        library.play(track)
        await fulfillment(of: [checking], timeout: 5)
        library.closeLibrary()
        let trim = try XCTUnwrap(cache.maintenance)
        resume.fulfill()
        let finished = expectation(description: "trim completed after cancelled acquisition")
        Task {
            await trim.value
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)
    }

    func testSaveDownloadsWhenVerifiedCacheSourceDisappears() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let bytes = Data("abc".utf8)
        var downloads = 0
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { request in
            if request.url?.lastPathComponent == "catalog" { return reply }
            downloads += 1
            return HostReply(data: bytes)
        })
        let transfer = library.transfer
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let entry = try XCTUnwrap(library.localCatalog?.entries.first)
        let cache = EvictedPlaybackCache(root: transfer.playbackCache.store.root)
        transfer.playbackCache = cache
        try cache.store.prepare()
        try bytes.write(to: cache.store.fileURL(entry))
        try await save(entry, with: transfer)
        XCTAssertEqual(downloads, 1)
        XCTAssertTrue(try files.database().hasAudioPin(entry))
        XCTAssertEqual(transfer.saveRequests.first?.state, .complete)
    }

    func testNewPinRejectsChangedBytesWithMatchingStamp() async throws {
        let (reply, _, _) = try fixture()
        let files = store()
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { request in
            request.url?.lastPathComponent == "catalog" ? reply : HostReply(status: 404)
        })
        let transfer = library.transfer
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        let entry = try XCTUnwrap(library.localCatalog?.entries.first)
        let url = files.fileURL(entry)
        let stamp = [FileAttributeKey.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)]
        try Data("abc".utf8).write(to: url)
        try FileManager.default.setAttributes(stamp, ofItemAtPath: url.path)
        let database = try files.database()
        XCTAssertEqual(try files.verifiedFile(entry, host: true, inventory: database), url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: Data("bad".utf8))
        try handle.close()
        try FileManager.default.setAttributes(stamp, ofItemAtPath: url.path)
        try await save(entry, with: transfer)
        XCTAssertFalse(try database.hasAudioPin(entry))
    }

    func testPinOnlySaveRecordsVerificationBeforeInventory() async throws {
        let (reply, _, _) = try fixture()
        var files = store()
        let library = makeLibrary(localStore: files, hostConfiguration: configuration { _ in reply })
        let transfer = library.transfer
        let address = try HostAddress("https://confirmed.example.test")
        _ = try await transfer.confirmHost(address, information: hostInformation(address))
        await library.inventoryTask?.value
        transfer.onSaved = nil
        let catalog = try XCTUnwrap(library.localCatalog)
        let entry = catalog.entries[0]
        try Data("abc".utf8).write(to: files.fileURL(entry))
        await transfer.requestSave([entry.track], scope: "pin-only")
        try await waitFor { transfer.saveRequests.first?.state == .complete }
        files.inventoryDigest = { _ in XCTFail("Pin-only save left no verification record"); return "" }
        let saved = try await CatalogStorage.shared.savedHostFiles(in: catalog, store: files)
        XCTAssertEqual(saved[entry.track.id], files.fileURL(entry))
    }

    func testAudioResumesWhileBytesGrow() async throws {
        let waits = RetryWaits()
        let client = HostAPIClient(address: try HostAddress("https://confirmed.example.test"),
                                   retrySleep: { await waits.record($0) })
        defer { client.stop() }
        let offsets: [Int64] = [4, 4, 4, 8, 8, 8, 12, 16, 20, 24, 28]
        let file = store().root
        var attempt = 0
        let result = try await client.retryAudioDownload { resume in
            XCTAssertEqual(resume, attempt == 0 ? nil : Data([UInt8(attempt)]))
            guard attempt < offsets.count else { return file }
            let held = offsets[attempt]
            attempt += 1
            throw InterruptedAudioDownload(error: URLError(.networkConnectionLost),
                                           resumeData: Data([UInt8(attempt)]), bytesHeld: held)
        }
        XCTAssertEqual(result, file)
        let delays = await waits.delays
        XCTAssertEqual(delays, [2, 4, 8, 16, 32, 64, 128, 256, 300, 300, 300].map { .seconds($0) })
    }

    func testAudioStopsAfterThreeResumesWithoutProgress() async throws {
        let waits = RetryWaits()
        let client = HostAPIClient(address: try HostAddress("https://confirmed.example.test"),
                                   retrySleep: { await waits.record($0) })
        defer { client.stop() }
        var attempts = 0
        do {
            _ = try await client.retryAudioDownload { _ in
                attempts += 1
                guard attempts <= 4 else { throw URLError(.badURL) }
                throw InterruptedAudioDownload(error: URLError(.networkConnectionLost),
                                               resumeData: Data([UInt8(attempts)]), bytesHeld: 4096)
            }
            XCTFail("Unexpected audio")
        } catch { XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost) }
        XCTAssertEqual(attempts, 4)
        let delays = await waits.delays
        XCTAssertEqual(delays, [.seconds(2), .seconds(4), .seconds(8)])
    }

    func testAudioStopsAfterThreeConsecutiveRateLimits() async throws {
        let waits = RetryWaits()
        var attempts = 0
        let client = HostAPIClient(address: try HostAddress("https://confirmed.example.test"),
                                   configuration: configuration { _ in
            attempts += 1
            guard attempts <= 3 else { throw URLError(.badURL) }
            return HostReply(status: 429, headers: ["Retry-After": "60"],
                             data: Data(#"{"error":"rate-limited","message":"busy"}"#.utf8))
        }, retrySleep: { await waits.record($0) })
        defer { client.stop() }
        do { _ = try await client.audio(sha256: audioSHA256); XCTFail("Unexpected audio") }
        catch { XCTAssertEqual(error as? HostAPIError, .rateLimited(60)) }
        XCTAssertEqual(attempts, 3)
        let delays = await waits.delays
        XCTAssertEqual(delays, [.seconds(60), .seconds(2), .seconds(60), .seconds(4)])
    }

    func testCorruptAudioAndArtworkNeverReachPlaybackOrStorage() async throws {
        let address = try HostAddress("https://confirmed.example.test")
        let (reply, _, jpeg) = try fixture()
        let id = String(repeating: "a", count: 64)
        let config = configuration { request in
            if request.url?.path == "/api/v1/catalog" { return reply }
            return HostReply(data: request.url?.path.contains("/artwork/") == true ? jpeg : Data("bad".utf8))
        }
        let files = store()
        let transfer = makeTransfer(store: files, hostConfiguration: config)
        let host = HostLibraryInfo.Host(id: node, address: address.origin.absoluteString)
        _ = try await transfer.confirmHost(address, information: HostLibraryInfo(library: libraryID, name: "Fixture", host: host,
                                                                                hosts: [host], role: "primary", marker: marker))
        let entry = try XCTUnwrap(files.load()?.entries.first)
        do { _ = try await transfer.playbackFile(entry.track); XCTFail("Accepted corrupt audio") }
        catch LocalMusicError.invalidData {}
        XCTAssertFalse(transfer.playbackCache.store.hasFile(entry))
        XCTAssertFalse(files.hasFile(entry))
        let source = try XCTUnwrap(transfer.makeLibrarySource())
        defer { source.stop() }
        do { _ = try await source.storedArtwork(id); XCTFail("Accepted corrupt image") }
        catch LocalMusicError.invalidData {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.artworkURL(asset: id).path))
    }

    #if os(macOS)
    func testReadsCatalogServedByConfiguredHeadlessBinary() async throws {
        guard let binary = ProcessInfo.processInfo.environment["SYNCSTR_HEADLESS_TEST_BINARY"] else {
            throw XCTSkip("Set SYNCSTR_HEADLESS_TEST_BINARY to run the host interoperability check")
        }
        let files = store()
        try files.prepare()
        let identity = files.root.appendingPathComponent("identity").path
        let log = files.root.appendingPathComponent("server.log")
        try Data().write(to: log)
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        func start(_ arguments: [String]) throws -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = arguments
            process.standardOutput = output
            try process.run()
            return process
        }
        let initialize = try start(["init", "--identity", identity])
        initialize.waitUntilExit()
        XCTAssertEqual(initialize.terminationStatus, 0)
        let address = try HostAddress("https://music.example.test")
        let server = try start(["serve", "--identity", identity, "--data", files.root.appendingPathComponent("data").path,
                                "--listen", "127.0.0.1:0", "--api-listen", "127.0.0.1:0", "--api-address", address.origin.absoluteString])
        defer { if server.isRunning { server.terminate(); server.waitUntilExit() } }
        let prefix = "Host API listening on "
        var origin: URL?
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while origin == nil, server.isRunning, ContinuousClock.now < deadline {
            let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
            origin = lines.first { $0.hasPrefix(prefix) }.flatMap { URL(string: String($0.dropFirst(prefix.count))) }
            if origin == nil { try await Task.sleep(for: .milliseconds(50)) }
        }
        let api = try XCTUnwrap(origin).appendingPathComponent("api/v1")
        func fetch(_ path: String, etag: String? = nil) async throws -> HostReply {
            var request = URLRequest(url: api.appendingPathComponent(path))
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = try XCTUnwrap(response as? HTTPURLResponse)
            var reply = HostReply(status: http.statusCode, data: data)
            reply.headers["ETag"] = http.value(forHTTPHeaderField: "ETag")
            return reply
        }
        let info = try await fetch("library")
        let catalog = try await fetch("catalog")
        let tag = try XCTUnwrap(catalog.headers["ETag"])
        let unchanged = try await fetch("catalog", etag: tag)
        let client = HostAPIClient(address: address, configuration: configuration { request in
            if request.url?.lastPathComponent == "library" { return info }
            return request.value(forHTTPHeaderField: "If-None-Match") == tag ? unchanged : catalog
        })
        defer { client.stop() }
        let library = try await client.library()
        guard case .updated(let update) = try await client.catalog(etag: nil) else { return XCTFail("Missing initial catalog") }
        XCTAssertEqual(update.catalog.id, library.library)
        XCTAssertEqual(update.marker, library.marker)
        guard case .unchanged = try await client.catalog(etag: update.etag) else { return XCTFail("Missing conditional response") }
    }
    #endif

    func testRefusesRedirectAndClassifiesProxyAndSyncstrErrors() async throws {
        let address = try HostAddress("https://confirmed.example.test")
        let target = try HostAddress("https://elsewhere.example.test")
        let cases: [(HostReply, HostAPIError)] = [
            (HostReply(status: 302, headers: ["Location": target.origin.absoluteString]), .notHost),
            (HostReply(status: 502), .notRunning),
            (HostReply(status: 502, data: Data("Bad Gateway".utf8)), .notRunning),
            (HostReply(status: 429, headers: ["Retry-After": "5"], data: Data(#"{"error":"rate-limited","message":"busy"}"#.utf8)), .rateLimited(5)),
            (HostReply(status: 503, data: Data(#"{"error":"future-code","message":"unavailable"}"#.utf8)), .status(503))
        ]
        for (reply, expected) in cases {
            let client = HostAPIClient(address: address, configuration: configuration { request in
                guard request.url?.host == address.host else {
                    XCTFail("Followed a redirect away from the confirmed address")
                    throw URLError(.badURL)
                }
                return reply
            })
            defer { client.stop() }
            do { _ = try await client.library(); XCTFail("Accepted error response") }
            catch { XCTAssertEqual(error as? HostAPIError, expected) }
        }
    }

    func testChoosingArtworkSendsTheReadTagAndRetriesOnceAfterTheCatalogChanged() async throws {
        let (reply, _, jpeg) = try fixture()
        let address = try HostAddress("https://confirmed.example.test")
        let tag = try XCTUnwrap(reply.headers["ETag"])
        let lock = NSLock()
        var changes: [(method: String, tag: String?, type: String?)] = []
        let transfer = makeTransfer(store: store(), hostConfiguration: configuration { request in
            switch request.url?.path {
            case "/api/v1/catalog": return reply
            case "/api/v1/albums/album-a/artwork":
                let count = lock.withLock {
                    changes.append((request.httpMethod ?? "", request.value(forHTTPHeaderField: "If-Match"),
                                    request.value(forHTTPHeaderField: "Content-Type")))
                    return changes.count
                }
                if count == 1 {
                    return HostReply(status: 412, data: Data(#"{"error":"precondition-failed","message":"changed"}"#.utf8))
                }
                return HostReply(status: 204)
            default: throw URLError(.badURL)
            }
        })
        _ = try await transfer.confirmHost(address, information: hostInformation(address))

        try await transfer.chooseAlbumArtwork("album-a", image: jpeg)
        try await transfer.chooseAlbumArtwork("album-a", image: nil)
        let sent = lock.withLock { changes }
        XCTAssertEqual(sent.map(\.method), ["PUT", "PUT", "DELETE"], "a stale catalog is read again and the change sent once more")
        XCTAssertEqual(sent.map(\.tag), [tag, tag, tag])
        XCTAssertEqual(sent.map(\.type), ["image/jpeg", "image/jpeg", nil])
    }

    func testArtworkChangeErrorsKeepTheirMeaning() async throws {
        let address = try HostAddress("https://confirmed.example.test")
        let cases: [(HostReply, HostAPIError)] = [
            (HostReply(status: 412, data: Data(#"{"error":"precondition-failed","message":"changed"}"#.utf8)), .stale),
            (HostReply(status: 422, data: Data(#"{"error":"invalid-image","message":"bad"}"#.utf8)), .invalidImage),
            // A host from before the write route answers 404 for the unknown path, like an unknown album.
            (HostReply(status: 404, data: Data(#"{"error":"not-found","message":"missing"}"#.utf8)), .notFound),
            (HostReply(status: 405, data: Data(#"{"error":"method-not-allowed","message":"GET only"}"#.utf8)), .method),
        ]
        for (reply, expected) in cases {
            let client = HostAPIClient(address: address, configuration: configuration { _ in reply })
            defer { client.stop() }
            do { try await client.chooseAlbumArtwork(album: "album-a", image: nil, etag: "W/\"tag\""); XCTFail("Accepted error response") }
            catch { XCTAssertEqual(error as? HostAPIError, expected) }
        }
    }
}

