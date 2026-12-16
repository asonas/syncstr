import SwiftUI

/// Only stable destinations belong here. Search text, dialogs and web content are transient.
protocol LibraryPage: Codable, Equatable {
    init()
    var needsPlaylists: Bool { get }
    @MainActor func validated(in library: Library, restoring: Bool) -> Self
}

struct SavedLibraryPage<Page: LibraryPage>: Codable {
    let libraryID: String
    let page: Page

    static func key(_ id: String) -> String { "libraryPage.v1." + id }

    static func read(_ id: String, scene: Data?, defaults: UserDefaults = .standard) -> Page {
        // The scene identifies an individual window. A fresh launch without OS restoration
        // uses the last focused window of this library, even after a forced quit.
        for data in [scene, defaults.data(forKey: key(id))].compactMap({ $0 }) {
            if let saved = try? JSONDecoder().decode(Self.self, from: data), saved.libraryID == id {
                return saved.page
            }
        }
        return Page()
    }

    func save(active: Bool, defaults: UserDefaults = .standard) -> Data? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        if active { defaults.set(data, forKey: Self.key(libraryID)) }
        return data
    }
}

#if os(macOS)
@MainActor
final class LibraryWindows {
    static let shared = LibraryWindows(defaults: .standard)
    private let defaults: UserDefaults
    private let key = "openLibraryWindows.v1"
    private var ids: [UUID]
    private var launched = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        ids = (defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:))
    }

    func takeLaunchWindows() -> [UUID] {
        guard !launched else { return [] }
        launched = true
        return ids
    }

    func record(_ id: UUID, focused: Bool) {
        if ids.contains(id) && !focused { return }
        ids.removeAll { $0 == id }
        ids.append(id)
        defaults.set(ids.map(\.uuidString), forKey: key)
    }

    func close(_ id: UUID) {
        ids.removeAll { $0 == id }
        defaults.set(ids.map(\.uuidString), forKey: key)
        defaults.removeObject(forKey: id.uuidString)
    }
}
#endif

extension Library {
    func navigableAlbum(_ id: String, hidden: Bool) -> String? {
        let canonical = localCatalog?.organization?.canonical(id) ?? id
        guard album(id: canonical) != nil, isAlbumHidden(canonical) == hidden else { return nil }
        return canonical
    }
}

struct BrowserPage: LibraryPage {
    var destination = LibraryDestination.recentlyAdded
    var selectedAlbum: String?
    var selectedArtist: String?
    var selectedPlaylist: String?
    var showingNowPlaying = false

    var needsPlaylists: Bool { selectedPlaylist != nil }

    @MainActor
    func validated(in library: Library, restoring: Bool) -> Self {
        var result = self
        if let id = selectedAlbum {
            result.selectedAlbum = library.navigableAlbum(id, hidden: destination == .hiddenAlbums)
            if result.selectedAlbum == nil && restoring { return Self() }
        }
        if let artist = selectedArtist, library.albums(for: artist).isEmpty {
            if restoring { return Self() }
            result.selectedArtist = nil
        }
        if let id = selectedPlaylist, !library.playlists.contains(where: { $0.id == id && $0.kind != "folder" }) {
            if restoring { return Self() }
            result.selectedPlaylist = nil
        }
        if library.current == nil { result.showingNowPlaying = false }
        return result
    }
}
