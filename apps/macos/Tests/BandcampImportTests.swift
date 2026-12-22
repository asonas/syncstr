#if DEBUG
import AVFoundation
import CryptoKit
import Foundation
import Testing
import ZIPFoundation

private actor FixtureBandcampLoginStore: BandcampLoginStore {
    var saved: BandcampCredentials?
    func load() -> BandcampCredentials? { saved }
    func save(_ credentials: BandcampCredentials) { saved = credentials }
    func remove() { saved = nil }
}

private final class BandcampFixture: URLProtocol {
    static func client(_ scenario: String = "ok") -> BandcampClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Self.self]
        return BandcampClient(BandcampCredentials(username: scenario, password: "fixture-only"), configuration: config)
    }

    static func audio(_ suffix: String) throws -> URL {
        try #require(Bundle(for: Self.self).url(forResource: "untagged", withExtension: suffix))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let scenario = items.first { $0.name == "u" }?.value
        let song = items.first { $0.name == "id" }?.value
        let album = #""id":"album+1","name":"Blue / Sky","artist":"Example","songCount":2"#
        var body: String
        var contentType = "application/json"
        var audio: Data?
        switch url.lastPathComponent {
        case "getAlbumList2.view":
            switch scenario {
            case "denied": body = #""status":"failed","error":{"code":40,"message":"fixture-only"}"#
            case "missing": body = #""status":"ok""#
            case "empty": body = #""status":"ok","albumList2":{}"#
            default: body = #""status":"ok","albumList2":{"album":[{\#(album)}]}"#
            }
        case "getAlbum.view":
            let first = scenario == "shortFile" ? #"{"id":"one","title":"First","size":9999999}"#
                : #"{"id":"one","title":"First","track":1,"suffix":"mp3"}"#
            let second = #"{"id":"two","title":"../Last","track":2,"artist":"Guest"}"#
            let list = scenario == "partial" ? first : first + "," + (scenario == "repeated" ? first : second)
            body = #""status":"ok","album":{\#(album),"song":[\#(list)]}"#
        case "download.view":
            if song == "two", scenario == "disconnected" {
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
            body = #""status":"failed","error":{"code":50}"#
            if scenario != "nonAudio" {
                contentType = "application/octet-stream"
                audio = try? Data(contentsOf: Self.audio(song == "one" ? "flac" : "mp3"))
            }
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let bytes = audio ?? Data(#"{"subsonic-response":{\#(body)}}"#.utf8)
        let headers = ["Content-Type": contentType, "Content-Length": String(bytes.count)]
        let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct BandcampImportTests {
    private let fm = FileManager.default
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    private func makeLibrary() throws -> URL {
        let url = root.appendingPathComponent("Music", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func tokenUsesFreshSaltAndOnlyTheFixedServiceAcceptsCredentials() throws {
        let client = BandcampFixture.client("a+b & c")
        let request = client.request(.getAlbumList2, offset: 100)
        let url = try #require(request.url)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let pairs = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(url.scheme == "https")
        #expect(url.host == "bandcamp.com")
        #expect(url.path == "/api/subsonic/rest/getAlbumList2.view")
        #expect(pairs["u"] == "a+b & c" && pairs["offset"] == "100")
        #expect(!url.absoluteString.contains("fixture-only") && pairs["p"] == nil)
        let salt = try #require(pairs["s"])
        #expect(!client.request(.getAlbumList2).url!.absoluteString.contains(salt))
        let token = Insecure.MD5.hash(data: Data(("fixture-only" + salt).utf8))
            .map { String(format: "%02x", $0) }.joined()
        #expect(pairs["t"] == token)
        let redirect = BandcampRedirects(allowAudio: true)
        #expect(redirect.redirectedRequest(url) == nil)
        #expect(redirect.redirectedRequest(URL(string: "https://bcbits.com.example.test/audio")!) == nil)
        #expect(redirect.redirectedRequest(URL(string: "http://bcbits.com/audio")!) == nil)
        let cdn = URL(string: "https://media.bcbits.com/audio?signature=example")!
        #expect(BandcampRedirects().redirectedRequest(cdn) == nil)
        #expect(redirect.redirectedRequest(cdn)?.url == cdn)
    }

    @Test func publicPingAndServiceErrorsCannotMasqueradeAsAnEmptyCollection() async throws {
        await #expect(throws: BandcampError.authentication) { try await BandcampFixture.client("denied").albums() }
        await #expect(throws: BandcampError.invalidResponse) { try await BandcampFixture.client("missing").albums() }
        #expect(try await BandcampFixture.client("empty").albums().isEmpty)
    }

    @Test @MainActor func onlyValidatedCredentialsPersistAndDisconnectKeepsRegisteredFiles() async throws {
        let music = try makeLibrary()
        defer { try? fm.removeItem(at: root) }
        let store = FixtureBandcampLoginStore()
        let credentials = BandcampCredentials(username: "ok", password: "fixture-only")
        let rejected = BandcampCredentials(username: "denied", password: "fixture-only")
        let state = BandcampCollection(loginStore: store) { BandcampFixture.client($0.username) }
        await #expect(throws: BandcampError.authentication) { try await state.connect(rejected, remember: true) }
        #expect(await store.load() == nil)
        #expect(state.client == nil && !state.savedLogin)
        try await state.connect(credentials, remember: true)
        #expect(await store.load()?.username == "ok")
        let restored = BandcampCollection(loginStore: store) { BandcampFixture.client($0.username) }
        restored.restore()
        await restored.task?.value
        let album = try #require(restored.albums.first)
        let key = restored.key(album)
        let client = try #require(restored.client)
        let result = try await BandcampImport.run(.purchased(album, client: client, key: key), to: music)
        restored.disconnect()
        await restored.task?.value
        #expect(await store.load() == nil)
        #expect(restored.albums.isEmpty && restored.client == nil && !restored.savedLogin)
        let folder = try await MusicFolder.scan(MusicFolderAccess(music)) { _, _ in }
        #expect(result.isRegistered(in: folder))
        state.imported = try await BandcampRecord.verifiedAlbums(in: folder)
        #expect(state.isImported(album))
        let expanded = BandcampAlbum(id: album.id, name: album.name, artist: album.artist, songCount: 3)
        #expect(!state.isImported(expanded))
    }

    @Test @MainActor func repeatedPagesKeepUniqueAlbumIDsAndStopPagination() {
        let state = BandcampCollection()
        let page = (0..<BandcampClient.pageSize).map {
            BandcampAlbum(id: String($0), name: "Name", artist: nil, songCount: nil)
        }
        state.applyPage(page, reset: true)
        #expect(state.hasMore)
        state.applyPage(page, reset: false)
        #expect(state.albums == page)
        #expect(!state.hasMore)
    }

    @Test @MainActor func importedTracksSurviveRestartWithoutCredentialsAndMissingAudioLosesStatus() async throws {
        let music = try makeLibrary()
        defer { try? fm.removeItem(at: root) }
        let client = BandcampFixture.client()
        let albums = try await client.albums()
        let album = try #require(albums.first)
        let key = BandcampRecord.key(username: "example", album: album.id)
        #expect(key != BandcampRecord.key(username: "another", album: album.id))
        let result = try await BandcampImport.run(.purchased(album, client: client, key: key), to: music)
        #expect(result.formats == ["FLAC", "MP3"])
        #expect(result.audioDetails.contains("FLAC 16 bit 44.1 kHz"))
        #expect(result.audioDetails.contains("MP3 44.1 kHz"))
        #expect(result.names.count == 2)
        let store = LocalMusicStore(root: root.appendingPathComponent("Store"))
        let library = Library(localStore: store)
        let opened = await library.refreshImportedFolder(music, original: nil)
        let folder = try #require(opened)
        #expect(result.isRegistered(in: folder))
        #expect(try await BandcampRecord.verifiedAlbums(in: folder) == [key: 2])
        #expect(library.albums.map(\.title) == ["Blue / Sky"])
        #expect(library.albums.first?.tracks.map(\.title) == ["First", "../Last"])
        let reopened = Library(localStore: store)
        await reopened.restoreLibrary()
        #expect(reopened.tracks == library.tracks)
        let other = try #require(reopened.musicFolder)
        let first = try #require(other.files.values.first)
        let original = try Data(contentsOf: first)
        try Data(repeating: 0, count: original.count).write(to: first)
        #expect(try await BandcampRecord.verifiedAlbums(in: other).isEmpty)
        try fm.removeItem(at: first)
        #expect(try await BandcampRecord.verifiedAlbums(in: other).isEmpty)
    }

    @Test(arguments: ["partial", "disconnected", "nonAudio", "shortFile", "repeated"])
    func rejectedOrInterruptedDownloadsPublishNothing(_ scenario: String) async throws {
        let music = try makeLibrary()
        defer { try? fm.removeItem(at: root) }
        let client = BandcampFixture.client(scenario)
        let albums = try await client.albums()
        let album = try #require(albums.first)
        await #expect(throws: BandcampError.self) {
            try await BandcampImport.run(.purchased(album, client: client, key: "test"), to: music)
        }
        #expect(try fm.contentsOfDirectory(atPath: music.path).isEmpty)
        if scenario == "disconnected" {
            let result = try await BandcampImport.run(.purchased(album, client: BandcampFixture.client(), key: "test"), to: music)
            #expect(result.names.count == 2)
        }
    }

    @Test @MainActor func zipFolderAndSingleFileRegistrationPreserveQueueAndDoNotOverwrite() async throws {
        let music = try makeLibrary()
        defer { try? fm.removeItem(at: root) }
        let mp3 = try BandcampFixture.audio("mp3")
        let flac = try BandcampFixture.audio("flac")
        let zip = root.appendingPathComponent("Example.zip")
        let archive = try Archive(url: zip, accessMode: .create)
        try archive.addEntry(with: "Album/01 青.flac", fileURL: flac, compressionMethod: .deflate)
        try archive.addEntry(with: "Album/02.mp3", fileURL: mp3)
        let result = try await BandcampImport.run(.local(zip), to: music)
        #expect(result.names == ["01 青.flac", "02.mp3"])
        #expect(try Data(contentsOf: result.directory.appendingPathComponent("01 青.flac")) == Data(contentsOf: flac))
        let library = Library(localStore: LocalMusicStore(root: root.appendingPathComponent("Store")))
        await library.openMusicFolder(music)?.value
        let initial = try #require(library.musicFolder)
        #expect(result.isRegistered(in: initial))
        library.startAlbum(library.tracks)
        library.pause()
        let queue = library.queue
        let expanded = root.appendingPathComponent("Another", isDirectory: true)
        try fm.createDirectory(at: expanded, withIntermediateDirectories: true)
        try fm.copyItem(at: BandcampFixture.audio("m4a"), to: expanded.appendingPathComponent("Third.m4a"))
        let additional = try await BandcampImport.run(.local(expanded), to: music)
        let refreshed = await library.refreshImportedFolder(music, original: initial.access)
        #expect(additional.isRegistered(in: try #require(refreshed)))
        #expect(library.queue == queue && !library.playing && library.tracks.count == 3)
        await #expect(throws: BandcampError.duplicate) { try await BandcampImport.run(.local(zip), to: music) }
        await #expect(throws: BandcampError.duplicate) { try await BandcampImport.run(.local(mp3), to: music) }
        #expect(try fm.contentsOfDirectory(atPath: music.path).count == 2)
        #expect(fm.fileExists(atPath: zip.path))
    }

    @Test(arguments: ["First", "Other", "Missing"])
    func officialArchiveOnlyLinksWhenEveryTrackMatches(_ title: String) async throws {
        let music = try makeLibrary()
        defer { try? fm.removeItem(at: root) }
        let zip = root.appendingPathComponent("Album.zip")
        let archive = try Archive(url: zip, accessMode: .create)
        try archive.addEntry(with: "Example - Blue Sky - 01 \(title).flac", fileURL: BandcampFixture.audio("flac"))
        if title != "Missing" {
            try archive.addEntry(with: "Example - Blue Sky - 02 Last.m4a", fileURL: BandcampFixture.audio("m4a"))
        }
        // This fixture refuses the second network download. A linked ZIP only needs the song list.
        let client = BandcampFixture.client("disconnected")
        let albums = try await client.albums()
        let album = try #require(albums.first)
        let source = BandcampImport.Source.purchased(album, client: client, key: "test", files: zip)
        if title == "First" {
            let result = try await BandcampImport.run(source, to: music)
            let folder = try await MusicFolder.scan(MusicFolderAccess(music)) { _, _ in }
            #expect(result.isRegistered(in: folder))
            #expect(try await BandcampRecord.verifiedAlbums(in: folder) == ["test": 2])
            #expect(folder.albums.first?.title == album.name)
            #expect(result.formats == ["FLAC", "M4A"])
        } else {
            await #expect(throws: BandcampError.wrongRelease) { try await BandcampImport.run(source, to: music) }
            #expect(try fm.contentsOfDirectory(atPath: music.path).isEmpty)
        }
    }

    @Test func cancellingAfterOneDownloadCleansUpAndAllowsRetry() async throws {
        let music = try makeLibrary()
        defer { try? fm.removeItem(at: root) }
        let client = BandcampFixture.client()
        let albums = try await client.albums()
        let album = try #require(albums.first)
        let source = BandcampImport.Source.purchased(album, client: client, key: "test")
        let task = Task {
            try await BandcampImport.run(source, to: music) { progress in
                if progress.hasPrefix("Downloading track 2 of 2") { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try fm.contentsOfDirectory(atPath: music.path).isEmpty)
        #expect(try await BandcampImport.run(source, to: music).names.count == 2)
    }

    @Test func appleLosslessImportPreservesTheFileAndReportsTheSourceBitDepth() async throws {
        let music = try makeLibrary()
        defer { try? fm.removeItem(at: root) }
        let original = root.appendingPathComponent("Lossless.m4a")
        do {
            let file = try AVAudioFile(forWriting: original, settings: [
                AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1, AVEncoderBitDepthHintKey: 24
            ])
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4800))
            buffer.frameLength = buffer.frameCapacity
            try #require(buffer.floatChannelData).pointee.initialize(repeating: 0, count: Int(buffer.frameLength))
            try file.write(from: buffer)
        }
        let result = try await BandcampImport.run(.local(original), to: music)
        #expect(result.audioDetails == ["ALAC 24 bit 48 kHz"])
        let destination = result.directory.appendingPathComponent(original.lastPathComponent)
        #expect(try Data(contentsOf: original) == Data(contentsOf: destination))
    }

    @Test func unreadableSecondZipEntryDoesNotPublishTheFirstTrack() async throws {
        let music = try makeLibrary()
        defer { try? fm.removeItem(at: root) }
        let zip = root.appendingPathComponent("Incomplete.zip")
        do {
            let archive = try Archive(url: zip, accessMode: .create)
            try archive.addEntry(with: "01.flac", fileURL: BandcampFixture.audio("flac"))
            try archive.addEntry(with: "02.mp3", fileURL: BandcampFixture.audio("mp3"))
        }
        var bytes = try Data(contentsOf: zip)
        let lastHeader = try #require(bytes.range(of: Data([0x50, 0x4b, 0x01, 0x02]), options: .backwards))
        bytes[lastHeader.lowerBound] = 0
        try bytes.write(to: zip)
        await #expect(throws: BandcampError.invalidArchive) { try await BandcampImport.run(.local(zip), to: music) }
        #expect(try fm.contentsOfDirectory(atPath: music.path).isEmpty)
    }

    @Test(arguments: ["../Outside.flac", "/Outside.flac", "UnsafeLink", "invalid.flac"])
    func rejectsUntrustedArchivesWithoutLeavingFiles(_ path: String) async throws {
        let music = try makeLibrary()
        defer { try? fm.removeItem(at: root) }
        let zip = root.appendingPathComponent("Example.zip")
        let archive = try Archive(url: zip, accessMode: .create)
        try archive.addEntry(with: "01.flac", fileURL: BandcampFixture.audio("flac"))
        let data = Data("not an audio file".utf8)
        try archive.addEntry(with: path, type: path == "UnsafeLink" ? .symlink : .file,
                             uncompressedSize: Int64(data.count)) { _, _ in data }
        await #expect(throws: BandcampError.self) { try await BandcampImport.run(.local(zip), to: music) }
        #expect(try fm.contentsOfDirectory(atPath: music.path).isEmpty)
    }
}
#endif
