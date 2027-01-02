import SwiftUI

enum PhoneStyle {
    static let carbon = AppearanceColors.sidebar
    static let graphite = AppearanceColors.content
    static let signal = AppearanceColors.accent
    static let button = AppearanceColors.action
    static let secondary = AppearanceColors.secondary
}

enum PhoneTab: Hashable, Codable { case library, search, settings }

private struct PhonePlayerAccessory<Content: View>: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @ViewBuilder var content: (Bool) -> Content

    var body: some View { content(placement == .inline) }
}

enum TabletSection: String, CaseIterable, Identifiable, Codable {
    // The raw values are persisted in restored navigation state; keep them stable
    // and show `title` to the listener.
    case recent = "最近追加した項目", albums = "アルバム", artists = "アーティスト", songs = "曲"
    case hidden = "非表示にしたアルバム", search = "検索", settings = "設定"
    case playlists = "すべてのプレイリスト"
    var id: Self { self }
    var title: String {
        switch self {
        case .recent: String(localized: "Recently Added", comment: "Library section and screen title.")
        case .albums: String(localized: "Albums", comment: "Library section and screen title.")
        case .artists: String(localized: "Artists", comment: "Library section and screen title.")
        case .songs: String(localized: "Songs", comment: "Library section and screen title.")
        case .hidden: String(localized: "Hidden Albums", comment: "Library section and screen title.")
        case .search: String(localized: "Search", comment: "Library section and screen title.")
        case .settings: String(localized: "Settings", comment: "Library section and screen title.")
        case .playlists: String(localized: "All Playlists", comment: "Library section and screen title.")
        }
    }
    var icon: String {
        switch self {
        case .recent, .albums, .hidden: "layers"
        case .artists: "users"
        case .songs, .playlists: "music"
        case .search: "search"
        case .settings: "settings"
        }
    }
}

enum PhoneRoute: Hashable, Codable {
    case category(TabletSection)
    case album(String)
    case artist(String, origin: String? = nil)
    case playlist(String)
}

// With the album pane open, the list column leaves out the album the pane
// shows, and the album an artist page was opened from. Returning from that
// artist restores its album to the pane, so one Back pops only one page:
// popping twice during one transition left the album in both columns.
enum PaneRoutes {
    /// The list column's routes. `inPane` tells whether the pane can show an album.
    static func list(_ path: [PhoneRoute], inPane: (String) -> Bool) -> [PhoneRoute] {
        var routes: [PhoneRoute] = []
        for (index, route) in path.enumerated() {
            if case let .album(id) = route, inPane(id) {
                let next = path.indices.contains(index + 1) ? path[index + 1] : nil
                if next == nil { continue }
                if case let .artist(_, origin)? = next, origin == id { continue }
            }
            routes.append(route)
        }
        return routes
    }

    /// The full path after the list column changed from `path`'s list to `list`.
    static func path(from list: [PhoneRoute], replacing path: [PhoneRoute],
                     inPane: (String) -> Bool) -> [PhoneRoute] {
        let previous = Self.list(path, inPane: inPane)
        if list == previous { return path }
        var routes: [PhoneRoute] = []
        for route in list {
            if case let .artist(_, origin?) = route, inPane(origin), routes.last != .album(origin) {
                routes.append(.album(origin))
            }
            routes.append(route)
        }
        if list.count < previous.count, Array(previous.prefix(list.count)) == list,
           case let .artist(_, origin?) = previous[list.count], inPane(origin) {
            routes.append(.album(origin))
        }
        return routes
    }
}

struct PhonePage: LibraryPage {
    var tab = PhoneTab.library
    var section = TabletSection.recent
    var path: [PhoneRoute] = []
    var showingNowPlaying = false

    // Keep one typed stack in the split view's detail column. Replacing it with
    // an unbound stack while a detail is pushed can crash when SwiftUI compares
    // paths. Settings and Search hide the library path without discarding it.
    var tabletPath: [PhoneRoute] {
        get { tab == .library ? path : [] }
        set { if tab == .library { path = newValue } }
    }

    var sidebarSelection: TabletSection? {
        get {
            switch tab {
            case .library: section
            case .search: .search
            case .settings: .settings
            }
        }
        set {
            guard let newValue else { return }
            switch newValue {
            case .search: tab = .search
            case .settings: tab = .settings
            default:
                if section != newValue { path = [] }
                section = newValue
                tab = .library
            }
        }
    }

    var needsPlaylists: Bool {
        path.contains {
            if case .playlist = $0 { return true }
            return false
        }
    }

    var albumBrowserOrigin: String? {
        let detail: PhoneRoute?
        if section == .albums || section == .hidden { detail = path.first }
        else if path.first == .category(.albums) || path.first == .category(.hidden) { detail = path.dropFirst().first }
        else { return nil }
        guard case let .album(id) = detail else { return nil }
        return id
    }

    @MainActor
    func validated(in library: Library, restoring: Bool) -> Self {
        var result = self
        if library.current == nil { result.showingNowPlaying = false }
        var hidden = section == .hidden || path.first == .category(.hidden)
        result.path = []
        for step in path {
            let target: PhoneRoute?
            switch step {
            case .category: target = step
            case let .album(id):
                target = library.navigableAlbum(id, hidden: hidden).map(PhoneRoute.album)
            case let .artist(name, origin):
                // An artist always lists visible albums, even when opened from Hidden Albums.
                hidden = false
                target = library.albums(for: name).isEmpty ? nil :
                    .artist(name, origin: origin.flatMap { library.navigableAlbum($0, hidden: false) })
            case let .playlist(id):
                target = library.playlists.contains { $0.id == id } ? step : nil
            }
            guard let target else { return restoring ? Self() : result }
            result.path.append(target)
        }
        return result
    }
}

struct PhoneRoot: View {
    @ObservedObject var library: Library
    @Binding var hostSetup: HostSetupRequest?
    @Binding var page: PhonePage
    @State private var searchText = ""
    @State private var openedAlbumID: String?
    @State private var bandcamp: BandcampRequest?
    @FocusState private var searchFocused: Bool
    @State private var width: CGFloat = 0
    @State private var landscape = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    // iPad keeps its category sidebar. Every other layout choice follows the
    // available space, so a resizable iPhone window needs no device check.
    private var usesSidebar: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var showsWelcome: Bool {
        !library.connected && !library.transfer.usesHostCatalog && library.tracks.isEmpty
    }
    // A wide iPhone window keeps the list beside the album opened from it.
    private var showsAlbumPane: Bool { width >= 700 && !dynamicTypeSize.isAccessibilitySize }
    private var paneAlbum: Album? {
        guard showsAlbumPane, case let .album(id)? = page.path.last else { return nil }
        return library.album(id: id)
    }

    var body: some View {
        VStack(spacing: 0) {
            if library.restoringSession {
                VStack(spacing: 16) {
                    ProgressView()
                    Text("Connecting to Library…")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Group {
                    if showsWelcome {
                        welcome
                    } else if usesSidebar {
                        tabletNavigation
                            .safeAreaInset(edge: .bottom) {
                                if library.current != nil {
                                    miniPlayer().padding(8).frame(maxWidth: 704)
                                        .glassEffect(.regular, in: Capsule()).padding(20)
                                }
                            }
                    } else {
                        tabs.tabBarMinimizeBehavior(.onScrollDown)
                            .tabViewBottomAccessory(isEnabled: library.current != nil) {
                                PhonePlayerAccessory { compact in miniPlayer(compact: compact) }
                            }
                    }
                }
            }
        }
        .background(PhoneStyle.graphite)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { landscape = $0 }
        .modifier(OfflineSaveRemoval(library: library, enabled: !page.showingNowPlaying))
        .sheet(item: $hostSetup) { HostConnectionView(transfer: library.transfer, request: $0) }
        .sheet(item: $bandcamp) { request in BandcampView(library: library, request: request) }
        .sheet(isPresented: $page.showingNowPlaying) {
            PhoneNowPlaying(library: library, landscape: landscape)
                // The default form sheet on iPad stays narrower than the 700 points the queue-beside layout needs.
                .presentationSizing(.page)
                .presentationDragIndicator(.visible)
                .presentationBackground(PhoneStyle.graphite)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let message = library.message {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        RegenIcon(name: "circle-alert", size: 20)
                        Text(message).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("library-error-message")
                        if !dynamicTypeSize.isAccessibilitySize {
                            Button("Dismiss") { library.message = nil }
                        }
                    }
                    if dynamicTypeSize.isAccessibilitySize {
                        Button("Dismiss") { library.message = nil }
                    }
                }
                .padding()
                .background(PhoneStyle.carbon)
            }
        }
        .onChange(of: library.navigationID) {
            searchText = ""
            openedAlbumID = nil
        }
        .onChange(of: page.albumBrowserOrigin, initial: true) {
            if let id = page.albumBrowserOrigin { openedAlbumID = id }
        }
    }

    private var tabletNavigation: some View {
        NavigationSplitView {
            List(selection: $page.sidebarSelection) {
                Section("Library") {
                    ForEach(TabletSection.allCases.filter { $0 != .playlists }) { section in
                        sidebarLabel(section, icon: section.icon)
                    }
                }
                Section("Discover") {
                    Button { bandcamp = BandcampRequest() } label: {
                        Label { Text("Bandcamp") } icon: { RegenIcon(name: "music") }
                    }.accessibilityIdentifier("bandcamp-open")
                }
                Section("Playlists") {
                    sidebarLabel(.playlists, icon: "music")
                }
            }
            .navigationTitle("Library")
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 300)
        } detail: {
            NavigationStack(path: $page.tabletPath) {
                category(page.sidebarSelection ?? .recent)
                    .navigationDestination(for: PhoneRoute.self, destination: detail)
            }
        }
        // Changing the sidebar selection pops the old detail. A returning tab
        // needs a fresh split view whose first detail already has its saved path.
        .id(page.tab)
    }

    /// White on the accent fill of the selected row, like the other filled controls.
    private func sidebarLabel(_ section: TabletSection, icon: String) -> some View {
        let filled = page.sidebarSelection == section && horizontalSizeClass == .regular
        return Label { Text(section.title) } icon: { RegenIcon(name: icon) }
            .foregroundStyle(filled ? Color.white : AppearanceColors.primary)
            .tag(section)
    }

    @ViewBuilder
    private func category(_ section: TabletSection) -> some View {
        switch section {
        case .recent:
            if library.connected { recentAlbums } else { catalog }
        case .albums:
            if library.connected {
                PhoneAlbumBrowser(library: library, path: browserPath, openedID: $openedAlbumID)
            } else { catalog }
        case .hidden: PhoneAlbumBrowser(library: library, path: browserPath, openedID: $openedAlbumID, hidden: true)
        case .artists: artistList
        case .songs: songList(library.catalogTracks).navigationTitle("Songs")
        case .playlists: PlaylistBrowser(library: library)
        case .search: search
        case .settings: settings
        }
    }

    @ViewBuilder
    private func detail(_ route: PhoneRoute) -> some View {
        switch route {
        case let .category(section): category(section)
        case let .album(id):
            if let album = library.album(id: id) { albumDetail(album) }
        case let .artist(artist, origin): artistDetail(artist, origin: origin)
        case let .playlist(id):
            if let document = library.playlists.first(where: { $0.id == id }) {
                if document.kind == "folder" {
                    PlaylistBrowser(library: library, parent: id)
                } else {
                    PlaylistDetail(library: library, document: document)
                }
            }
        }
    }

    private var artistList: some View {
        List(library.artistNames, id: \.self) { artist in
            let albums = library.albums(for: artist)
            NavigationLink(value: PhoneRoute.artist(artist)) {
                HStack(spacing: 16) {
                    PhoneArtwork(url: albums.first?.coverArt.flatMap { library.artworkURL(for: $0) }, radius: 28)
                        .frame(width: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(artist).font(.body.weight(.semibold)).foregroundStyle(AppearanceColors.primary)
                        Text("\(albums.count) albums").font(.subheadline).foregroundStyle(PhoneStyle.secondary)
                    }
                }
                .frame(minHeight: 60)
            }
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("artist-\(artist)")
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(PhoneStyle.graphite)
        .navigationTitle("Artists")
        .navigationBarTitleDisplayMode(.large)
    }

    private func artistDetail(_ artist: String, origin: String? = nil) -> some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 32) {
                        ForEach(library.albums(for: artist)) { album in
                            NavigationLink(value: PhoneRoute.album(album.id)) {
                                HStack(spacing: 20) {
                                    PhoneArtwork(url: album.coverArt.flatMap { library.artworkURL(for: $0) })
                                        .frame(width: dynamicTypeSize.isAccessibilitySize ? 80 : 128)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(album.title).font(.headline).foregroundStyle(AppearanceColors.primary)
                                        Text("\(album.tracks.count) tracks").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("album-\(album.id)")
                            .id(album.id)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, origin == nil ? 20 : geometry.size.height / 2)
                }
                .task(id: origin) {
                    if let origin { proxy.scrollTo(origin, anchor: .center) }
                }
            }
        }
        .background(PhoneStyle.graphite)
        .navigationTitle(artist)
        .toolbar {
            Button("Bandcamp") { bandcamp = BandcampRequest(page: BandcampPage.search(artist)) }
                .accessibilityLabel("Find Releases on Bandcamp")
                .accessibilityIdentifier("bandcamp-artist")
        }
    }

    private var tabs: some View {
        TabView(selection: $page.tab) {
            Tab("Library", image: "regen-layers", value: PhoneTab.library) {
                HStack(spacing: 0) {
                    NavigationStack(path: listPath) {
                        catalog.navigationDestination(for: PhoneRoute.self, destination: detail)
                    }
                    .environment(\.horizontalSizeClass, paneAlbum == nil ? horizontalSizeClass : .compact)
                    if let album = paneAlbum {
                        Divider()
                        NavigationStack { albumDetail(album) }
                            .id(album.id)
                            .frame(width: width / 2)
                    }
                }
            }
            Tab("Settings", image: "regen-settings", value: PhoneTab.settings) { NavigationStack { settings } }
            Tab(value: PhoneTab.search, role: .search) { NavigationStack { search } } label: {
                Label("Search", image: "regen-search")
            }
        }
    }

    // With the album pane showing, the list stack ends at the page that
    // opened the album. Narrowing the window pushes the album onto it again.
    private var listPath: Binding<[PhoneRoute]> {
        let inPane = { (id: String) in showsAlbumPane && library.album(id: id) != nil }
        return Binding(
            get: { PaneRoutes.list(page.path, inPane: inPane) },
            set: { page.path = PaneRoutes.path(from: $0, replacing: page.path, inPane: inPane) })
    }

    // Opening an album from the list replaces the one in the pane rather than
    // pushing it onto the list. The iPad split view has no pane.
    private var browserPath: Binding<[PhoneRoute]> { usesSidebar ? $page.path : listPath }

    private var welcome: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image("syncstr-mark").resizable().frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
                    Text(verbatim: "Syncstr").font(.title2.bold())
                }
                .padding(.top, 24)
                Image("OnboardingSleeves").resizable().scaledToFit()
                    .frame(maxHeight: dynamicTypeSize.isAccessibilitySize ? 120 : 240)
                    .padding(.vertical, 32)
                    .accessibilityHidden(true)
                Text("Your music,\non this \(UIDevice.current.localizedModel) too.")
                    .font(.largeTitle.bold()).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text("Play what you like from your own library.\nSaved tracks play offline too.")
                    .font(.subheadline).foregroundStyle(PhoneStyle.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 16)
                VStack(spacing: 16) {
                    Button { hostSetup = HostSetupRequest() } label: {
                        Text("Connect to Host").font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(PhoneStyle.button, in: Capsule())
                    }
                    Button {
                        hostSetup = HostSetupRequest(input: .text(HostAddress.samples.origin.absoluteString))
                    } label: {
                        Text("Try the Sample Library").font(.headline).foregroundStyle(PhoneStyle.signal)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(PhoneStyle.carbon, in: Capsule())
                    }
                    .accessibilityIdentifier("welcome-sample")
                    Button("Find Music on Bandcamp") { bandcamp = BandcampRequest() }
                        .foregroundStyle(PhoneStyle.signal).frame(minHeight: 44)
                        .accessibilityIdentifier("bandcamp-open")
                }
                .buttonStyle(.plain)
                .padding(.top, 32)
                .padding(.bottom, 20)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
        .background(PhoneStyle.graphite)
    }

    private var catalog: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Library").font(.headline)
                VStack(spacing: 0) {
                    ForEach([TabletSection.recent, .artists, .albums, .songs, .hidden]) { section in
                        NavigationLink(value: PhoneRoute.category(section)) {
                            categoryLabel(section.title, icon: section.icon)
                        }
                    }
                }
                .buttonStyle(.plain)
                if !usesSidebar {
                    Button { bandcamp = BandcampRequest() } label: {
                        categoryLabel(String(localized: "Find Music on Bandcamp"), icon: "music")
                    }.buttonStyle(.plain).accessibilityIdentifier("bandcamp-open")
                }
                Text("Playlists").font(.headline)
                NavigationLink(value: PhoneRoute.category(.playlists)) {
                    categoryLabel(TabletSection.playlists.title, icon: "music")
                }.buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recently Added").font(.title3.bold())
                    if !library.connected && !library.transfer.usesHostCatalog {
                        Button("Connect to Host") { hostSetup = HostSetupRequest() }
                    } else if library.tracks.isEmpty {
                        Text("No music yet.")
                    }
                    recentAlbumGrid
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 20)
        }
        .background(PhoneStyle.graphite)
        .navigationTitle("Library")
        .toolbarTitleDisplayMode(.inlineLarge)
        .modifier(LibraryRefresh(library: library))
    }

    private func categoryLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            RegenIcon(name: icon).foregroundStyle(PhoneStyle.signal)
            Text(title).font(.title3).foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            RegenIcon(name: "chevron-right").foregroundStyle(.secondary)
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    private var albumGrid: some View { albumGrid(library.albums) }

    private var recentAlbums: some View {
        ScrollView {
            recentAlbumGrid.padding(20)
        }
        .overlay {
            if library.recentlyAddedSections.isEmpty {
                ContentUnavailableView("No Music Yet", systemImage: "square.stack")
            }
        }
        .background(PhoneStyle.graphite)
        .navigationTitle("Recently Added")
    }

    private func recentHeader(_ month: Date?) -> some View {
        Group {
            if let month {
                Text(month, format: .dateTime.year().month(.wide))
            } else { Text("Date Added Unknown") }
        }.font(.headline).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    // Compact width: the newest month is a shelf of large covers and earlier
    // months are rows. Wider layouts and accessibility sizes keep the grid.
    @ViewBuilder private var recentAlbumGrid: some View {
        if horizontalSizeClass == .compact && !dynamicTypeSize.isAccessibilitySize {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(library.recentlyAddedSections.enumerated()), id: \.element.id) { index, section in
                    recentHeader(section.month).padding(.top, index == 0 ? 0 : 16)
                    if index == 0 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 16) {
                                ForEach(section.albums) { album in
                                    NavigationLink(value: PhoneRoute.album(album.id)) {
                                        albumTile(album, radius: ArtworkRadius.shelf, title: .headline).frame(width: 228)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("album-\(album.id)")
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                        .padding(.horizontal, -20)
                        .padding(.top, 16)
                        .padding(.bottom, 16)
                    } else {
                        ForEach(section.albums) { album in
                            NavigationLink(value: PhoneRoute.album(album.id)) {
                                HStack(spacing: 16) {
                                    PhoneArtwork(url: album.coverArt.flatMap { library.artworkURL(for: $0) }, radius: ArtworkRadius.row)
                                        .frame(width: 56)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(album.title).font(.body.weight(.semibold))
                                            .foregroundStyle(AppearanceColors.primary).lineLimit(2)
                                        Text(album.artist).font(.subheadline)
                                            .foregroundStyle(PhoneStyle.secondary).lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    RegenIcon(name: "chevron-right", size: 18).foregroundStyle(PhoneStyle.secondary)
                                }
                                .frame(minHeight: 76)
                                // A divider takes its direction from the nearest stack, here the row.
                                .overlay(alignment: .bottom) { VStack { Divider() }.padding(.leading, 72) }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("album-\(album.id)")
                        }
                    }
                }
            }
        } else {
            recentMonthGrid
        }
    }

    private func albumTile(_ album: Album, radius: CGFloat = ArtworkRadius.grid, title: Font = .callout) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PhoneArtwork(url: album.coverArt.flatMap { library.artworkURL(for: $0) }, radius: radius)
            VStack(alignment: .leading, spacing: 4) {
                Text(album.title).font(title.bold()).foregroundStyle(AppearanceColors.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(album.artist).font(.subheadline).foregroundStyle(PhoneStyle.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
        }
    }

    private var recentMonthGrid: some View {
        LazyVGrid(columns: dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 160), spacing: 20)], alignment: .leading, spacing: 32) {
            ForEach(library.recentlyAddedSections) { section in
                Section {
                    albumGridItems(section.albums)
                } header: {
                    recentHeader(section.month)
                }
            }
        }
    }

    private func albumGrid(_ albums: [Album], sorted: Bool = true) -> some View {
        LazyVGrid(columns: dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 160), spacing: 20)], spacing: 32) {
            albumGridItems(sorted ? library.sortedAlbums(albums) : albums)
        }
    }

    private func albumGridItems(_ albums: [Album]) -> some View {
        ForEach(albums) { album in
            NavigationLink(value: PhoneRoute.album(album.id)) { albumTile(album) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("album-\(album.id)")
        }
    }

    private func albumDetail(_ album: Album) -> some View {
        return GeometryReader { geometry in
            List {
                let wide = geometry.size.width >= 700 && !dynamicTypeSize.isAccessibilitySize
                let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 32)) : AnyLayout(VStackLayout(spacing: 20))
                let artworkSize = max(0, min(geometry.size.width - 80, dynamicTypeSize.isAccessibilitySize ? 120 : 320))
                layout {
                    PhoneArtwork(url: album.coverArt.flatMap { library.artworkURL(for: $0) })
                        .frame(width: artworkSize)
                    VStack(alignment: wide ? .leading : .center, spacing: 20) {
                        VStack(alignment: wide ? .leading : .center, spacing: 4) {
                            Text(album.title).font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                            if let artist = album.detailArtist, artist != "V.A.", !library.albums(for: artist).isEmpty {
                                Button(artist) { page.path.append(.artist(artist, origin: album.id)) }
                                    .font(.body).foregroundStyle(PhoneStyle.signal).buttonStyle(.plain)
                            } else {
                                Text(album.detailArtist ?? album.artist).font(.body).foregroundStyle(PhoneStyle.secondary)
                            }
                            Text("\(album.tracks.count) tracks").font(.caption).foregroundStyle(PhoneStyle.secondary)
                        }
                        .multilineTextAlignment(wide ? .leading : .center)
                        if wide { Spacer(minLength: 20) }
                        HStack(spacing: 20) {
                            Button { library.startAlbum(album.tracks, shuffled: true) } label: {
                                Image(systemName: "shuffle").font(.system(size: 24)).frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain).foregroundStyle(PhoneStyle.signal)
                            .accessibilityLabel("Shuffle Album")
                            .accessibilityIdentifier("album-shuffle")
                            Button {
                                library.startAlbum(album.tracks)
                            } label: {
                                HStack(spacing: 8) {
                                    RegenIcon(name: "filled-play")
                                    Text("Play")
                                }
                                .frame(width: 176).frame(minHeight: 44)
                                // The list can offer less height than large text needs.
                                .fixedSize(horizontal: false, vertical: true)
                                .background(PhoneStyle.button, in: RoundedRectangle(cornerRadius: 8))
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .disabled(album.tracks.isEmpty)
                            .accessibilityLabel("Play")
                            .accessibilityIdentifier("album-play")
                            if library.showsOfflineSaveControls {
                                OfflineSaveControls(library: library, tracks: album.tracks, scope: "album:" + album.id, iconOnly: true)
                                    .foregroundStyle(PhoneStyle.signal)
                                    .accessibilityIdentifier("album-save")
                            } else if !wide {
                                Spacer().frame(width: 44)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            if library.showsOfflineSaveControls {
                                let progress = library.saveProgress(for: album.tracks, scope: "album:" + album.id)
                                if progress.pending {
                                    Text("\(progress.saved) of \(progress.total) tracks saved")
                                        .font(.caption).foregroundStyle(.secondary).offset(y: 20)
                                }
                            }
                        }
                    }
                    .frame(minHeight: wide ? artworkSize : nil, alignment: .top)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .padding(.bottom, 20)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                ForEach(Array(album.tracks.enumerated()), id: \.element.id) { index, track in
                    trackRow(track, in: album.tracks, index: index + 1)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                        .listRowBackground(library.current?.id == track.id ? PhoneStyle.button : Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(PhoneStyle.graphite)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Find on Bandcamp") {
                bandcamp = BandcampRequest(page: BandcampPage.search("\(album.artist) \(album.title)"))
            }
            .accessibilityIdentifier("bandcamp-album")
        }
    }

    private var searchPlacement: SearchFieldPlacement {
        !usesSidebar && verticalSizeClass == .compact
            ? .navigationBarDrawer(displayMode: .always) : .automatic
    }

    private var search: some View {
        Group {
            if searchText.isEmpty {
                ContentUnavailableView {
                    Label { Text("Search Music") } icon: { RegenIcon(name: "search", size: 48) }
                } description: {
                    Text("Search for songs, albums, and artists.")
                }
            } else if library.tracks(matching: searchText).isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                songList(library.tracks(matching: searchText))
            }
        }
        .navigationTitle("Search")
        .searchable(text: $searchText, placement: searchPlacement, prompt: "Songs, Albums, Artists")
        .searchFocused($searchFocused)
        .scrollDismissesKeyboard(.interactively)
        .simultaneousGesture(TapGesture().onEnded { searchFocused = false })
        .onDisappear { searchFocused = false }
        .background(PhoneStyle.graphite)
    }

    private func songList(_ tracks: [Track]) -> some View {
        List(tracks) { track in
            trackRow(track, in: tracks)
        }
        .scrollContentBackground(.hidden)
        .background(PhoneStyle.graphite)
    }

    private func trackRow(_ track: Track, in tracks: [Track], index: Int? = nil) -> some View {
        let current = library.current?.id == track.id
        let accented = current && index != nil
        return PhoneTrackRowSurface(selected: accented) { hovered in
            HStack(spacing: 8) {
                Button {
                    start(track, in: tracks)
                } label: {
                    HStack(spacing: 8) {
                        if let index {
                            Group {
                                if current && library.loading {
                                    ProgressView().tint(.white).accessibilityLabel(library.playbackLoadingLabel)
                                } else if current || hovered {
                                    RegenIcon(name: "filled-play").foregroundStyle(accented ? .white : PhoneStyle.signal)
                                } else { Text(verbatim: "\(index)").font(.subheadline).foregroundStyle(PhoneStyle.secondary) }
                            }
                            .frame(width: 24)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(track.title).font(.callout)
                                .foregroundStyle(accented ? .white : current ? PhoneStyle.signal : AppearanceColors.primary)
                            Text(track.artist ?? String(localized: "Unknown Artist"))
                                .font(.subheadline).foregroundStyle(accented ? Color.white : PhoneStyle.secondary)
                        }
                        Spacer(minLength: 8)
                        if index == nil && library.current?.id == track.id {
                            if library.loading {
                                ProgressView().accessibilityLabel(library.playbackLoadingLabel)
                            } else {
                                RegenIcon(name: library.playing ? "activity" : "filled-pause")
                                    .accessibilityLabel(library.playing ? String(localized: "Playing") : String(localized: "Selected"))
                            }
                        }
                        if index == nil, let duration = track.duration {
                            Text(time(duration)).font(.caption).monospacedDigit().foregroundStyle(PhoneStyle.secondary)
                        }
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("track-\(track.id)")
                .accessibilityValue(library.current?.id == track.id ? (library.loading ? library.playbackLoadingLabel : library.playing ? String(localized: "Playing") : String(localized: "Selected")) : "")
                if library.showsOfflineSaveControls {
                    OfflineSaveControls(library: library, tracks: [track], scope: "track:" + track.id, compact: true)
                        .buttonStyle(.borderless)
                        .foregroundStyle(accented ? Color.white : PhoneStyle.signal)
                        .tint(accented ? .white : PhoneStyle.signal)
                }
            }
        }
        .contextMenu {
            if library.showsOfflineSaveControls && library.isLocalCopyRemovalPending(track) {
                Text("Waiting to Remove Saved Copy")
            } else if library.showsOfflineSaveControls && library.canRemoveLocalCopy(track) {
                Button("Remove from This Device", role: .destructive) { library.localCopiesToRemove = [track] }.disabled(library.transfer.busy)
            }
        }
    }

    private func miniPlayer(compact: Bool = false) -> some View {
        HStack(spacing: 8) {
            Button { page.showingNowPlaying = true } label: {
                HStack(spacing: 8) {
                    artwork(library.current?.coverArt, size: compact ? 28 : 36)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(library.current?.title ?? "").fontWeight(.semibold).lineLimit(1)
                        if !compact && dynamicTypeSize <= .xLarge {
                            Text(library.loading ? library.playbackLoadingLabel : library.playbackFailure != nil ? String(localized: "Can’t play. Check details.") : library.current?.artist ?? "").foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .font(.subheadline)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Now Playing for \(library.current?.title ?? "")")
            .accessibilityIdentifier("mini-player-open")
            .accessibilityValue(library.current?.artist ?? "")
            Button { library.togglePlayback() } label: {
                RegenIcon(name: !library.loading && library.playing ? "filled-pause" : "filled-play", size: 28)
                    .foregroundStyle(PhoneStyle.signal)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(library.current == nil || library.loading)
            .accessibilityLabel(library.loading ? String(localized: "Play") : library.playbackAction)
        }
        .padding(.horizontal, compact ? 8 : 16)
    }

    private var settings: some View {
        Form {
            LibrarySettingsSection(library: library) { hostSetup = $0 }
            SavedMusicSettingsSection(library: library)
            PlaybackCacheSettingsSection(library: library)
            Section { AppearanceSettings() }
            SupportLinks()
            Section {
                NavigationLink("Playback Diagnostics") { PlaybackDiagnosticList(recorder: library.diagnostics) }
                AppVersionRow()
            }
        }
        .scrollContentBackground(.hidden)
        .background(PhoneStyle.graphite)
        .navigationTitle("Settings")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Back to Library") { page.tab = .library }
            }
        }
    }

    private func artwork(_ id: String?, size: CGFloat) -> some View {
        PhoneArtwork(url: id.flatMap { library.artworkURL(for: $0) }, radius: ArtworkRadius.row)
            .frame(width: size, height: size)
    }

    private func start(_ track: Track, in tracks: [Track]) {
        searchFocused = false
        library.play(track, in: tracks)
    }

    private func time(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let value = Int(max(0, seconds))
        return "\(value / 60):\(String(format: "%02d", value % 60))"
    }
}

private struct LibraryRefresh: ViewModifier {
    @ObservedObject var library: Library

    @ViewBuilder func body(content: Content) -> some View {
        if library.transfer.retainsHostCatalog { content }
        else { content.refreshable { library.reload() } }
    }
}
