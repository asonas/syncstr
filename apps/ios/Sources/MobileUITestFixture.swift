#if DEBUG
    import Foundation
    import WebKit

    @MainActor
    enum MobileUITestFixture {
        static func showBandcampPage(_ page: URL, in view: WKWebView) -> Bool {
            guard ProcessInfo.processInfo.arguments.contains("--ui-fixture") else { return false }
            let query = URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
            let detail = (query ?? "Fixture Ensemble").replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            let html = """
            <html><head><meta name="viewport" content="width=device-width"></head>
            <body><h1>\(query == nil ? "Blue Sky" : "Search")</h1><p>\(detail)</p></body></html>
            """
            let release = URL(string: "https://fixture-ensemble.bandcamp.com/album/blue-sky")
            view.loadHTMLString(html, baseURL: query == nil ? release : page)
            return true
        }

        static func makeLibrary() throws -> Library {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("ui-fixture-" + UUID().uuidString)
            let library = Library(localStore: LocalMusicStore(root: root))
            let entries = (0..<281).map { index in
                LocalEntry(
                    track: Track(
                        id: "fixture-\(index)", title: "曲 \(index + 1) 夜の輪郭",
                        artist: index == 1 ? "Guest Artist" : "Fixture Ensemble", album: "Album \(index / 11 + 1)",
                        albumId: "album-\(index / 11)", duration: 10, track: index % 11 + 1, suffix: "wav", size: 44,
                        addedAt: 1_700_000_000_000 - Int64(index)),
                    sha256: String(repeating: "a", count: 64), artwork: nil)
            }
            var catalog = LocalCatalog(id: "ui-fixture", name: "UI Fixture", entries: entries, source: .host)
            catalog.organize()
            let database = try library.localStore.database()
            let host = try HostConnection(address: HostAddress("https://music.example.test"), library: catalog.id,
                                          name: catalog.name, hosts: [])
            func playlist(_ name: String, kind: String, parent: String? = nil) -> PlaylistDocument {
                PlaylistDocument(id: "fixture:" + name, sourceLibrary: "fixture", sourcePlaylist: name,
                                 sourceFingerprint: String(repeating: "b", count: 64), name: name, kind: kind,
                                 parent: parent.map { "fixture:" + $0 }, definition: [:], items: [])
            }
            let playlists = [
                playlist("Zoo Mix", kind: "snapshot"), playlist("Alpha Mix", kind: "manual"),
                playlist("Mix Folder", kind: "folder"),
                playlist("beta set", kind: "snapshot", parent: "Mix Folder"),
                playlist("Live Set", kind: "manual", parent: "Mix Folder"),
            ]
            try database.saveHostCatalog(CatalogUpdate(catalog: catalog, playlists: playlists, etag: "fixture"), connection: host, replacing: nil)
            _ = try database.forgetHost()
            return library
        }
    }
#endif
