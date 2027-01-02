import Foundation
import SQLite3
import Testing
#if os(iOS)
@testable import Syncstr
#endif

private func playlistDocument(_ name: String, kind: String, parent: String? = nil) -> PlaylistDocument {
    PlaylistDocument(id: "library:\(name)", sourceLibrary: "library", sourcePlaylist: name,
                     sourceFingerprint: String(repeating: "a", count: 64), name: name, kind: kind,
                     parent: parent.map { "library:\($0)" }, definition: [:], items: [])
}

@MainActor
struct LibraryPresentationTests {
#if os(macOS)
    @Test
    func relaunchReopensOnlyUnclosedWindowsOnceInFocusOrder() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UUID(), second = UUID()
        let windows = LibraryWindows(defaults: defaults)
        #expect(windows.takeLaunchWindows().isEmpty)
        windows.record(first, focused: true)
        windows.record(second, focused: true)
        windows.record(first, focused: true)
        windows.record(second, focused: false)

        let reopened = LibraryWindows(defaults: defaults)
        #expect(reopened.takeLaunchWindows() == [second, first])
        #expect(reopened.takeLaunchWindows().isEmpty)
        defaults.set(Data([1]), forKey: first.uuidString)
        defaults.set(Data([2]), forKey: second.uuidString)
        reopened.close(second)
        #expect(defaults.data(forKey: second.uuidString) == nil)
        #expect(defaults.data(forKey: first.uuidString) == Data([1]))
        let remaining = LibraryWindows(defaults: defaults)
        #expect(remaining.takeLaunchWindows() == [first])
        remaining.close(first)
        #expect(LibraryWindows(defaults: defaults).takeLaunchWindows().isEmpty)
    }
#endif

    @Test
    func savedPagesAreScopedToTheLibraryAndTheWindow() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        typealias Saved = SavedLibraryPage<BrowserPage>
        let album = BrowserPage(destination: .albums, selectedAlbum: "one")
        let songs = BrowserPage(destination: .songs)
        let scene = try #require(Saved(libraryID: "one", page: album).save(active: false, defaults: defaults))
        _ = Saved(libraryID: "one", page: songs).save(active: true, defaults: defaults)
        #expect(Saved.read("one", scene: scene, defaults: defaults) == album)
        #expect(Saved.read("one", scene: nil, defaults: defaults) == songs)
        #expect(Saved.read("two", scene: scene, defaults: defaults) == BrowserPage())
        defaults.set(Data([0]), forKey: Saved.key("one"))
        #expect(Saved.read("one", scene: Data([1]), defaults: defaults).destination == .recentlyAdded)
    }

    @Test
    func windowsSharePlaybackButRestoreTheirOwnDetailAndReturnPage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(localStore: LocalMusicStore(root: root))
        defer { library.closeLibrary() }
        library.tracks = [Track(id: "song", title: "Song", artist: "Artist", album: "Album", albumId: "album")]
        let first = LibraryBrowser(library: library)
        let second = LibraryBrowser(library: library)
        first.showArtist("Artist")
        first.openAlbum("album")
        second.navigate(.songs)
        second.search = "temporary"
        library.queue = library.tracks
        library.current = library.tracks.first
        first.page.showingNowPlaying = true
        let restored = first.page.validated(in: library, restoring: true)
        #expect(restored.showingNowPlaying && !library.playing)
        #expect(restored.selectedAlbum == "album" && restored.selectedArtist == "Artist")
        #expect(restored.destination == .artists && first.search.isEmpty)
        #expect(second.page == BrowserPage(destination: .songs))
        #expect(second.library.current == library.current && second.library.queue == library.tracks)

        library.current = nil
        #expect(!restored.validated(in: library, restoring: true).showingNowPlaying)
        library.tracks = []
        #expect(restored.validated(in: library, restoring: true) == BrowserPage())
        #expect(restored.validated(in: library, restoring: false) == BrowserPage(destination: .artists))
    }

    @Test
    func missingPlaylistFallsBackOnlyAfterThePlaylistInventoryArrives() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(localStore: LocalMusicStore(root: root))
        defer { library.closeLibrary() }
        let playlist = playlistDocument("playlist", kind: "manual")
        let page = BrowserPage(destination: .songs, selectedPlaylist: playlist.id)
        #expect(page.needsPlaylists && library.playlistRevision == nil)
        library.transfer.onHostPlaylists?([playlist], [])
        #expect(library.playlistRevision != nil)
        #expect(page.validated(in: library, restoring: true) == page)
        library.transfer.onHostPlaylists?([], [])
        #expect(page.validated(in: library, restoring: true) == BrowserPage())
        #expect(page.validated(in: library, restoring: false) == BrowserPage(destination: .songs))
    }

    @Test
    func recentSectionsSeparateMonthsAndKeepMissingDatesLast() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(localStore: LocalMusicStore(root: root))
        let browser = LibraryBrowser(library: library)
        defer { library.closeLibrary() }
        library.tracks = [
            Track(id: "older-member", title: "Older member", artist: nil, album: "Spring", albumId: "spring", addedAt: 1_736_942_400_000),
            Track(id: "newer-member", title: "Newer member", artist: nil, album: "Spring", albumId: "spring", addedAt: 1_768_478_400_000),
            Track(id: "same-month", title: "Same month", artist: nil, album: "January", albumId: "january", addedAt: 1_768_392_000_000),
            Track(id: "last-year", title: "Last year", artist: nil, album: "December", albumId: "december", addedAt: 1_765_800_000_000),
            Track(id: "unknown", title: "Unknown", artist: nil, albumId: "unknown")
        ]
        let sections = library.recentlyAddedSections
        #expect(sections.count == 3)
        #expect(sections[0].albums.map(\.id) == ["spring", "january"])
        #expect(sections[1].albums.map(\.id) == ["december"])
        #expect(sections[2].month == nil)
        #expect(sections[2].albums.map(\.id) == ["unknown"])
        #expect(Calendar.current.component(.month, from: try #require(sections[0].month)) == 1)
        #expect(Calendar.current.component(.year, from: try #require(sections[0].month)) == 2026)
        browser.search = "January"
        #expect(browser.visibleRecentlyAddedSections.count == 1)
        #expect(browser.visibleRecentlyAddedSections[0].albums.map(\.id) == ["january"])
    }

    @Test
    func unnamedAlbumsUseTrackTitlesWithoutChangingMetadataOrIdentity() {
        let tracks = [
            Track(id: "one", title: "First song", artist: nil, album: nil, albumId: "one"),
            Track(id: "two", title: "Second song", artist: nil, album: " \n", albumId: "two"),
            Track(id: "named", title: "Song", artist: "Artist", album: "Named album", albumId: "named")
        ]
        let albums = Library.preparedAlbums(tracks, organization: nil)
        #expect(albums.map(\.title) == ["First song", "Named album", "Second song"])
        #expect(Set(albums.map(\.id)) == ["one", "two", "named"])
        #expect(albums.first?.artist == String(localized: "Unknown Artist"))
        #expect(albums.first?.tracks == [tracks[0]])
        #expect(Track(id: "empty", title: " ", artist: nil).albumDisplayTitle == String(localized: "Unknown Album"))
    }

    @Test
    func recentlyAddedUsesSharedDatesAndStableLegacyOrderAfterReopening() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalMusicStore(root: root)
        let entries = [
            Track(id: "first", title: "Song", artist: "Artist", album: "Z", addedAt: 100),
            Track(id: "second", title: "Song", artist: "Artist", album: "A", addedAt: 200),
            Track(id: "legacy", title: "Song", artist: "Artist", album: "Legacy")
        ].enumerated().map { index, track in
            var track = track
            track.suffix = "mp3"
            track.size = 4
            return LocalEntry(track: track, sha256: String(repeating: String(index + 1), count: 64), artwork: nil)
        }
        let catalog = LocalCatalog(id: "fixture", name: "Fixture", entries: entries)
        let library = Library(localStore: store)
        let browser = LibraryBrowser(library: library)
        defer { library.closeLibrary() }
        try showHostCatalog(catalog, in: library)
        #expect(library.recentlyAddedAlbums.map(\.title) == ["A", "Z", "Legacy"])
        #expect(browser.page.destination == .recentlyAdded)
        #expect(browser.visibleAlbums.map(\.title) == ["A", "Z", "Legacy"])
        library.albumSortDescending = true
        #expect(library.recentlyAddedAlbums.map(\.title) == ["A", "Z", "Legacy"])
        #expect(browser.visibleAlbums.map(\.title) == ["A", "Z", "Legacy"])
        browser.search = "Z"
        #expect(browser.visibleAlbums.map(\.title) == ["Z"])
        browser.search = "Artist"
        #expect(browser.visibleAlbums.map(\.title) == ["A", "Z", "Legacy"])
        browser.search = ""
        browser.navigate(.albums)
        #expect(library.albumSortDescending)
        #expect(browser.visibleAlbums.map(\.title) == ["Z", "Legacy", "A"])
        let reopened = Library(localStore: store)
        defer { reopened.closeLibrary() }
        try showStoredCatalog(in: reopened)
        #expect(reopened.recentlyAddedAlbums.map(\.id) == library.recentlyAddedAlbums.map(\.id))
        #expect(reopened.tracks.first(where: { $0.id == "legacy" })?.addedAt == nil)
        let album = try #require(reopened.albums.first(where: { $0.title == "Z" }))
        reopened.tracks.append(Track(id: "new", title: "New song", artist: "Artist", album: "Z", albumId: album.id, addedAt: 300))
        #expect(reopened.recentlyAddedAlbums.map(\.title) == ["Z", "A", "Legacy"])
    }

    @Test
    func albumDetailsAbbreviateMultipleArtistsWithoutChangingCredits() {
        let tracks = [
            Track(id: "one", title: "First", artist: "Artist A", album: "Collection", albumId: "collection"),
            Track(id: "two", title: "Second", artist: "Artist B", album: "Collection", albumId: "collection")
        ]
        var organization = AlbumOrganization()
        organization.importEntries(tracks.map {
            LocalEntry(track: $0, sha256: String(repeating: "a", count: 64), artwork: nil)
        })
        let album = Library.preparedAlbums(tracks, organization: organization).first
        #expect(album?.artist == ["Artist A", "Artist B"].joined(separator: String(localized: ", ")))
        #expect(album?.detailArtist == String(localized: "V.A."))
        #expect(Set(album?.tracks.compactMap(\.artist) ?? []) == ["Artist A", "Artist B"])
        for index in organization.tracks.indices {
            organization.tracks[index].imported.albumArtist = "Album Artist"
        }
        #expect(Library.preparedAlbums(tracks, organization: organization).first?.detailArtist == "Album Artist")
        #expect(Library.preparedAlbums([tracks[0]], organization: nil).first?.detailArtist == "Artist A")
    }

    @Test
    func albumSortingUsesNaturalOrderAndSecondaryFieldWithoutChangingQueue() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(localStore: LocalMusicStore(root: root))
        let browser = LibraryBrowser(library: library)
        defer { library.closeLibrary() }
        library.tracks = [
            Track(id: "ten", title: "Song", artist: "B", album: "Album 10"),
            Track(id: "two-b", title: "Song", artist: "B", album: "Album 2"),
            Track(id: "two-a", title: "Song", artist: "A", album: "Album 2"),
            Track(id: "one-b", title: "Song", artist: "B", album: "Album 1")
        ]
        library.queue = library.tracks
        browser.navigate(.albums)
        #expect(browser.visibleAlbums.map { $0.tracks[0].id } == ["one-b", "two-a", "two-b", "ten"])
        library.albumSortField = .artist
        #expect(browser.visibleAlbums.map { $0.tracks[0].id } == ["two-a", "one-b", "two-b", "ten"])
        library.albumSortDescending = true
        #expect(browser.visibleAlbums.map { $0.tracks[0].id } == ["ten", "two-b", "one-b", "two-a"])
        library.albumSortField = .title
        #expect(browser.visibleAlbums.map { $0.tracks[0].id } == ["ten", "two-b", "two-a", "one-b"])
        browser.search = "Album 2"
        #expect(browser.visibleAlbums.map { $0.tracks[0].id } == ["two-b", "two-a"])
        #expect(library.queue.map(\.id) == ["ten", "two-b", "two-a", "one-b"])
    }

    @Test
    func testCatalogAndOrganizationUpdatesRefreshAlbumsArtistsAndArtwork() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let images = try AlbumArtworkTests.fixture()
        let blue = try #require(images.organization.artwork?.assets[images.blue])
        let red = try #require(images.organization.artwork?.assets[images.red])
        let first = LocalEntry(track: Track(id: "one", title: "First disc", artist: "B", album: "Collection", track: 9, discNumber: 1, suffix: "mp3", size: 4),
                               sha256: String(repeating: "a", count: 64), artwork: nil,
                               importedAlbum: ImportedAlbumMetadata(title: "Collection", artist: "B", albumArtist: nil, compilationValues: ["1"], release: nil))
        let second = LocalEntry(track: Track(id: "two", title: "Second disc", artist: "A", album: "Collection", track: 1, discNumber: 2, suffix: "mp3", size: 4),
                                sha256: String(repeating: "b", count: 64), artwork: nil,
                                importedAlbum: ImportedAlbumMetadata(title: "Collection", artist: "A", albumArtist: nil, compilationValues: ["1"], release: nil))
        var catalog = LocalCatalog(id: "fixture", name: "Fixture", entries: [second, first])
        catalog.organize(folders: ["one": "Collection", "two": "Collection"])
        try catalog.organization?.captureArtwork(blue, track: "one", source: "music", context: first.sha256)
        try catalog.organization?.captureArtwork(red, track: "two", source: "embedded", context: second.sha256)
        let library = Library(localStore: LocalMusicStore(root: root))
        let browser = LibraryBrowser(library: library)
        try showHostCatalog(catalog, in: library)
        let album = try #require(library.albums.first)
        #expect(library.albums.count == 1)
        #expect(album.tracks.map(\.id) == ["one", "two"])
        #expect(album.artist == ["B", "A"].joined(separator: String(localized: ", ")))
        #expect(album.coverArt == images.red)
        #expect(library.album(id: album.id)?.tracks.map(\.id) == ["one", "two"])
        #expect(library.albums(for: "B").map(\.id) == [album.id])
        #expect(library.tracks(for: "A").map(\.id) == ["two"])

        var updated = try #require(library.localCatalog)
        try updated.organization?.chooseArtwork(blue, album: album.id)
        try showHostCatalog(updated, in: library)
        #expect(library.album(id: album.id)?.coverArt == images.blue)
        updated.organization?.set(subject: album.id, kind: "artwork", value: nil)
        try showHostCatalog(updated, in: library)
        #expect(library.album(id: album.id)?.coverArt == images.red)

        var replacement = first
        replacement.track = Track(id: "one", title: "Renamed track", artist: "C", album: "Renamed album", suffix: "mp3", size: 4)
        replacement.importedAlbum = ImportedAlbumMetadata(title: "Renamed album", artist: "C", albumArtist: "Album artist", compilationValues: [], release: nil)
        try showHostCatalog(LocalCatalog(id: "fixture", name: "Fixture", entries: [replacement]), in: library)
        #expect(library.albums.count == 1)
        #expect(library.albums.first?.title == "Renamed album")
        #expect(library.albums.first?.artist == "Album artist")
        #expect(browser.artists == ["C"])
        #expect(library.albums(for: "B").isEmpty)
        #expect(library.tracks(for: "A").isEmpty)
        #expect(library.album(id: album.id) == nil)
        library.closeLibrary()
        #expect(library.albums.isEmpty)
        #expect(browser.artists.isEmpty)
        #expect(library.tracks(for: "C").isEmpty)
    }

    @Test
    func testSelectionAndPlaybackUpdatesBrowseRetainedCatalogWithoutBlocking() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let images = try AlbumArtworkTests.fixture()
        var organization = AlbumOrganization()
        organization.artwork = AlbumArtwork(assets: [images.blue: try #require(images.organization.artwork?.assets[images.blue])])
        var entries: [LocalEntry] = []
        for number in 0..<2000 {
            let id = "track-\(number)"
            let album = "album-\(number / 10)"
            let metadata = ImportedAlbumMetadata(title: album, artist: "Artist \(number / 10)", albumArtist: nil, compilationValues: [], release: nil)
            let track = Track(id: id, title: "Track \(number)", artist: metadata.artist, album: album,
                              albumId: album, track: number % 10, suffix: "mp3", size: 4)
            entries.append(LocalEntry(track: track, sha256: String(repeating: "a", count: 64), artwork: nil, importedAlbum: metadata))
            organization.tracks.append(OrganizationTrack(id: id, sha256: String(repeating: "a", count: 64), imported: metadata, importedAlbumID: album))
            if number % 10 == 0 { organization.albums.append(OrganizationAlbum(id: album, title: album)) }
            organization.artwork?.candidates.append(ArtworkCandidate(id: id, track: id, source: "embedded", context: "file", asset: images.blue, parents: []))
        }
        let library = Library(localStore: LocalMusicStore(root: root))
        let browser = LibraryBrowser(library: library)
        try showHostCatalog(LocalCatalog(id: "fixture", name: "Fixture", entries: entries, organization: organization), in: library)
        let start = ProcessInfo.processInfo.systemUptime
        for number in 0..<3 {
            browser.page.selectedAlbum = "album-\(number)"
            library.position = Double(number)
            #expect(library.albums.count == 200)
            #expect(browser.visibleTracks.count == 10)
            #expect(browser.artists.count == 200)
            #expect(library.albums.first?.coverArt == images.blue)
        }
        #expect(ProcessInfo.processInfo.systemUptime - start < 0.2,
                "Warm browsing must not rebuild the catalog for selection or playback updates")
        library.closeLibrary()
    }

    @Test
    func selectedPlaylistClosesWhenTheHostRemovesItOrTheLibraryNavigatesAway() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(localStore: LocalMusicStore(root: root))
        let browser = LibraryBrowser(library: library)
        defer { library.closeLibrary() }
        let folder = playlistDocument("folder", kind: "folder")
        let playlist = playlistDocument("playlist", kind: "manual", parent: "folder")
        library.transfer.onHostPlaylists?([folder, playlist], [])
        browser.navigate(.songs)
        browser.page.selectedAlbum = "album"
        browser.page.showingNowPlaying = true
        browser.openPlaylist(playlist.id)
        #expect(browser.page.selectedPlaylist == playlist.id)
        #expect(browser.page.selectedAlbum == nil && !browser.page.showingNowPlaying)
        library.transfer.onHostPlaylists?([folder, playlist], [])
        #expect(browser.page.selectedPlaylist == playlist.id)
        library.transfer.onHostPlaylists?([folder], [])
        browser.page = browser.page.validated(in: library, restoring: false)
        #expect(browser.page.selectedPlaylist == nil)
        #expect(browser.page.destination == .songs)
        library.transfer.onHostPlaylists?([folder, playlist], [])
        browser.openPlaylist(playlist.id)
        browser.search = "only in the playlist"
        library.transfer.onHostPlaylists?([folder], [])
        browser.page = browser.page.validated(in: library, restoring: false)
        #expect(browser.search.isEmpty, "A removed playlist's search must not filter the screen behind it")
        library.transfer.onHostPlaylists?([folder, playlist], [])
        browser.openPlaylist(playlist.id)
        browser.navigate(.albums)
        #expect(browser.page.selectedPlaylist == nil)
    }

    @Test
    func openingAnAlbumFromAPlaylistLeavesThePlaylist() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(localStore: LocalMusicStore(root: root))
        let browser = LibraryBrowser(library: library)
        defer { library.closeLibrary() }
        let playlist = playlistDocument("playlist", kind: "manual")
        library.transfer.onHostPlaylists?([playlist], [])
        browser.openPlaylist(playlist.id)
        browser.search = "query"
        browser.page.showingNowPlaying = true
        browser.openAlbum("album")
        #expect(browser.page.selectedAlbum == "album")
        #expect(browser.page.selectedPlaylist == nil)
        #expect(browser.search.isEmpty && !browser.page.showingNowPlaying)
    }

    @Test
    func playlistOutlineOpensOnlyExpandedFolders() {
        let folder = playlistDocument("folder", kind: "folder")
        let inner = playlistDocument("inner", kind: "folder", parent: "folder")
        let nested = playlistDocument("nested", kind: "manual", parent: "inner")
        let top = playlistDocument("top", kind: "snapshot")
        let outline = PlaylistOutline([folder, top, inner, nested])
        func names(_ expanded: Set<String>) -> [String] { outline.rows(expanding: expanded).map(\.document.name) }
        #expect(names([]) == ["folder", "top"])
        #expect(names([folder.id]) == ["folder", "inner", "top"])
        #expect(names([inner.id]) == ["folder", "top"])
        #expect(names([folder.id, inner.id]) == ["folder", "inner", "nested", "top"])
        #expect(outline.rows(expanding: [folder.id, inner.id]).map(\.depth) == [0, 1, 2, 0])
    }

    @Test
    func playlistOutlineSortsFoldersFirstAndMixesPlaylistKindsInASCIIOrder() {
        let outline = PlaylistOutline([
            playlistDocument("z", kind: "folder"),
            playlistDocument("東京", kind: "manual"),
            playlistDocument("mix", kind: "snapshot"),
            playlistDocument("2", kind: "manual"),
            playlistDocument("Zoo", kind: "manual"),
            playlistDocument("A", kind: "folder"),
            playlistDocument("10", kind: "snapshot"),
            playlistDocument("b", kind: "snapshot", parent: "A"),
            playlistDocument("a", kind: "manual", parent: "A"),
        ])
        #expect(outline.rows(expanding: ["library:A"]).map(\.document.name) ==
                ["A", "a", "b", "z", "10", "2", "Zoo", "mix", "東京"])
    }

    @Test
    func playlistOutlineEndsWhenAFolderIsItsOwnParentUnderStringEquality() {
        let composed = playlistDocument("\u{E9}", kind: "folder")
        let decomposed = playlistDocument("e\u{301}", kind: "folder", parent: "\u{E9}")
        let rows = PlaylistOutline([composed, decomposed]).rows(expanding: [composed.id])
        #expect(rows.map { Array($0.document.id.utf8) } == [Array(composed.id.utf8), Array(decomposed.id.utf8)])
        #expect(rows.map(\.depth) == [0, 1])
    }

    @Test
    func ancestorsRunFromTheParentUpAndEndOnACycle() {
        let folder = playlistDocument("folder", kind: "folder")
        let inner = playlistDocument("inner", kind: "folder", parent: "folder")
        let nested = playlistDocument("nested", kind: "manual", parent: "inner")
        #expect([folder, inner, nested].ancestors(of: nested.id) == [inner.id, folder.id])
        #expect([folder, inner, nested].ancestors(of: folder.id).isEmpty)
        let first = playlistDocument("first", kind: "folder", parent: "second")
        let second = playlistDocument("second", kind: "folder", parent: "first")
        #expect([first, second].ancestors(of: first.id).count <= 2)
    }
}
