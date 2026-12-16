import AVFoundation
import CryptoKit
import XCTest
@testable import Syncstr

final class LocalLibraryTests: XCTestCase {
    @MainActor
    func testRestoredLibraryPathSurvivesSettingsAndDropsUnavailableDetails() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(localStore: LocalMusicStore(root: root))
        defer { library.closeLibrary() }
        library.tracks = [Track(id: "one", title: "Track", artist: "Artist", album: "Title", albumId: "album")]
        var tablet = PhonePage()
        tablet.sidebarSelection = .albums
        tablet.path = [.album("album"), .artist("Artist", origin: "album")]
        let stack = tablet.path
        tablet.sidebarSelection = .search
        XCTAssertTrue(tablet.tabletPath.isEmpty)
        tablet.tabletPath = []
        tablet.sidebarSelection = .settings
        XCTAssertTrue(tablet.tabletPath.isEmpty)
        tablet.tabletPath = []
        let data = try JSONEncoder().encode(tablet)
        var restored = try JSONDecoder().decode(PhonePage.self, from: data).validated(in: library, restoring: true)
        restored.tab = .library
        XCTAssertEqual(restored.sidebarSelection, .albums)
        XCTAssertEqual(restored.tabletPath, stack)
        XCTAssertEqual(restored.albumBrowserOrigin, "album")
        let phone = PhonePage(path: [.category(.albums)] + restored.path)
        XCTAssertEqual(phone.albumBrowserOrigin, "album")
        restored.sidebarSelection = .songs
        XCTAssertTrue(restored.path.isEmpty)
        library.tracks = []
        XCTAssertEqual(phone.validated(in: library, restoring: true), PhonePage())
        XCTAssertEqual(phone.validated(in: library, restoring: false).path, [.category(.albums)])
    }

    @MainActor
    func testFirstLaunchHasNoLibraryAndUnsavedAudioCannotPlay() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = LocalMusicStore(root: root)
        var createdPlayer = false
        let library = Library(makePlayer: { url in
            createdPlayer = true
            return AVPlayer(url: url)
        }, localStore: files)
        await library.restoreLibrary()
        XCTAssertFalse(library.connected)
        XCTAssertFalse(library.restoringSession)
        XCTAssertNil(library.message)
        let track = Track(id: "unsaved", title: "Not Copied", artist: "Fixture Artist", suffix: "wav", size: 3)
        try showHostCatalog(LocalCatalog(id: UUID().uuidString, name: "Fixture Music", entries: [
            LocalEntry(track: track, sha256: String(repeating: "a", count: 64), artwork: nil)
        ]), in: library)
        library.play(track)
        XCTAssertFalse(createdPlayer)
        XCTAssertTrue(library.downloaded.isEmpty)
        for _ in 0..<200 where library.playbackFailure == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(library.playbackFailure)
        library.closeLibrary()
    }

    @MainActor
    func testColdLaunchRestoresDisconnectedHostCatalogAndPlaysSavedAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = LocalMusicStore(root: root)
        try files.prepare()
        let temporary = root.appendingPathComponent("fixture.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)!
        buffer.frameLength = 44100
        memset(buffer.floatChannelData![0], 0, Int(buffer.frameLength) * MemoryLayout<Float>.size)
        do {
            let file = try AVAudioFile(forWriting: temporary, settings: format.settings)
            try file.write(from: buffer)
        }
        let audio = try Data(contentsOf: temporary)
        let hash = SHA256.hash(data: audio).map { String(format: "%02x", $0) }.joined()
        let track = Track(id: "local-fixture", title: "First", artist: "Fixture Artist", album: "Fixture Album",
            duration: 1, track: 1, suffix: "wav", size: UInt64(audio.count))
        let entry = LocalEntry(track: track, sha256: hash, artwork: nil)
        try files.importFile(temporary, entry: entry, host: true)
        try saveHostFixture([entry], in: files)
        try files.database().saveAudioPin(entry)
        _ = try files.database().forgetHost()

        var playbackURL: URL?
        var player: AVPlayer?
        let restored = Library(makePlayer: { url in
            playbackURL = url
            let value = AVPlayer(url: url)
            player = value
            return value
        }, localStore: files)
        restored.transfer.beforeRestoringHost = { [weak restored] in
            XCTAssertEqual(restored?.restoringSession, true, "Do not build an empty navigation stack during launch")
        }
        await restored.restoreLibrary()
        XCTAssertFalse(restored.restoringSession)
        XCTAssertTrue(restored.connected)
        XCTAssertTrue(restored.transfer.retainsHostCatalog)
        XCTAssertEqual(restored.albums.first?.title, "Fixture Album")
        await restored.inventoryTask?.value
        XCTAssertEqual(restored.downloaded, [track.id])
        restored.setVolume(0.4)
        restored.play(restored.tracks[0])
        for _ in 0..<100 where playbackURL == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(playbackURL, files.fileURL(entry))
        for _ in 0..<100 where player?.currentItem?.status == .unknown {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(player?.currentItem?.status, .readyToPlay)
        XCTAssertEqual(player!.volume, 0.4, accuracy: 0.001)
        restored.setVolume(0)
        XCTAssertEqual(player?.volume, 0)
        restored.pause()
        restored.closeLibrary()
        XCTAssertTrue(files.hasFile(entry))
    }
}
