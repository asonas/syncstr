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
/// Keys that move through the Now Playing queue: the arrows, and Control-N and Control-P.
enum QueueKey: Equatable {
    case next, previous, play

    init?(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (event.specialKey, modifiers) {
        case (.downArrow?, []): self = .next
        case (.upArrow?, []): self = .previous
        case (.carriageReturn?, []), (.enter?, []): self = .play
        default:
            guard modifiers == .control else { return nil }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "n": self = .next
            case "p": self = .previous
            default: return nil
            }
        }
    }

    /// The queue position after a move, among the positions the search leaves visible.
    static func move(_ step: Int, from selection: Int?, current: Int?, in visible: [Int]) -> Int? {
        let start = [selection, current].lazy.compactMap { $0 }.compactMap { visible.firstIndex(of: $0) }.first
        guard let start else { return step > 0 ? visible.first : visible.last }
        return visible[min(max(start + step, 0), visible.count - 1)]
    }
}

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

struct RestoreLibraryPage<Page: LibraryPage>: ViewModifier {
    @ObservedObject var library: Library
    @Binding var page: Page
    var windowID: UUID?
    @SceneStorage("libraryPage.v1") private var scene: Data?
    @Environment(\.appearsActive) private var active
    @State private var restoredID: String?

    func body(content: Content) -> some View {
        Group {
            // Create the stack with its restored root and path together. Replacing
            // a visible root during launch can pop the newly restored detail.
            if library.navigationID == restoredID {
                content
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: library.catalogGeneration, initial: true) { reconcile() }
        .onChange(of: library.playlistRevision) { reconcile() }
        .onChange(of: page) { save() }
        .onChange(of: active) { if active { save() } }
    }

    private func reconcile() {
        guard let id = library.navigationID else {
            if restoredID != nil {
                restoredID = nil
                page = Page()
            }
            return
        }
        let restoring = id != restoredID
        var candidate = page
        if restoring {
            let saved = windowID.flatMap { UserDefaults.standard.data(forKey: $0.uuidString) } ?? scene
            candidate = SavedLibraryPage<Page>.read(id, scene: saved)
        }
        // A host can deliver the catalog and its playlists in two separate steps.
        guard !candidate.needsPlaylists || library.playlistRevision != nil else { return }
        let validated = candidate.validated(in: library, restoring: restoring)
        restoredID = id
        if validated != page { page = validated }
        else if restoring { save() }
    }

    private func save() {
        guard let id = restoredID, id == library.navigationID else { return }
        let data = SavedLibraryPage(libraryID: id, page: page).save(active: active)
        if let windowID { UserDefaults.standard.set(data, forKey: windowID.uuidString) }
        else { scene = data }
    }
}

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

/// Each window browses the same catalog and controls the same player independently.
@MainActor
final class LibraryBrowser: ObservableObject {
    let library: Library
    @Published var page = BrowserPage() {
        didSet { if oldValue.selectedPlaylist != page.selectedPlaylist { search = "" } }
    }
    @Published var search = ""

    init(library: Library) { self.library = library }

    func navigate(_ destination: LibraryDestination) {
        page = BrowserPage(destination: destination)
        search = ""
    }

    func openPlaylist(_ id: String) {
        page = BrowserPage(destination: page.destination, selectedPlaylist: id)
        search = ""
    }

    func openAlbum(_ id: String) {
        page = BrowserPage(destination: page.destination, selectedAlbum: id, selectedArtist: page.selectedArtist)
        search = ""
    }

    func showArtist(_ artist: String) {
        page = BrowserPage(destination: .artists, selectedArtist: artist)
        search = ""
    }

    var visibleRecentlyAddedSections: [RecentAlbumSection] {
        library.recentlyAddedSections.compactMap { section in
            let albums = section.albums.filter { search.isEmpty || $0.title.localizedStandardContains(search)
                || $0.artist.localizedStandardContains(search) }
            return albums.isEmpty ? nil : RecentAlbumSection(month: section.month, albums: albums)
        }
    }

    var visibleAlbums: [Album] {
        let albums: [Album]
        switch page.destination {
        case .recentlyAdded: albums = library.recentlyAddedAlbums
        case .hiddenAlbums: albums = library.hiddenAlbums
        default: albums = library.albums
        }
        let filtered = albums.filter { search.isEmpty || $0.title.localizedStandardContains(search)
            || $0.artist.localizedStandardContains(search) }
        return page.destination == .recentlyAdded ? filtered : library.sortedAlbums(filtered)
    }

    var artists: [String] {
        guard !search.isEmpty else { return library.artistNames }
        return library.artistNames.filter { $0.localizedStandardContains(search) }
    }

    var visibleTracks: [Track] {
        if !search.isEmpty { return library.tracks(matching: search) }
        if let id = page.selectedAlbum, let album = library.album(id: id) { return album.tracks }
        if let artist = page.selectedArtist { return library.tracks(for: artist) }
        return library.catalogTracks
    }
}
