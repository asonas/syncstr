import SwiftUI
import UniformTypeIdentifiers

enum Studio {
    static let carbon = AppearanceColors.sidebar
    static let graphite = AppearanceColors.content
    static let iron = AppearanceColors.separator
    static let control = AppearanceColors.control
    static let fog = AppearanceColors.secondary
    static let signal = AppearanceColors.accent
    static let button = AppearanceColors.action
}

struct StudioButton: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 20)
            .frame(minHeight: 44)
            .foregroundStyle(enabled ? (primary ? Color.white : AppearanceColors.primary) : Studio.fog)
            .background(primary && enabled ? Studio.button : Studio.carbon)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(primary && enabled ? Color.clear : Studio.iron, lineWidth: 1)
            }
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct LibraryView: View {
    @ObservedObject var library: Library
    let windowID: UUID
    @StateObject private var browser: LibraryBrowser

    init(library: Library, windowID: UUID) {
        self.library = library
        self.windowID = windowID
        _browser = StateObject(wrappedValue: LibraryBrowser(library: library))
    }

    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hostSetup: HostSetupRequest?
    // Onboarding shows the host steps in its own window rather than a sheet.
    @State private var onboardingHost: HostSetupRequest?
    @State private var artworkAlbum: Album?
    @State private var artworkFailure: String?
    @State private var albumScrollPosition = ScrollPosition(idType: String.self)
    @State private var expandedFolders = Set<String>()
    @State private var queueSearch = ""
    // The queue position the keyboard is on, separate from the playing track.
    @State private var queueSelection: Int?
    @State private var deckControlsHeight: CGFloat = 260
    @State private var bandcamp: BandcampRequest?

    var body: some View {
        VStack(spacing: 0) {
            if showsOnboarding {
                OnboardingView(library: library, explore: { bandcamp = BandcampRequest() },
                               connect: { onboardingHost = HostSetupRequest() }, hostSetup: onboardingHost) { onboardingHost = nil }
            } else if library.connected {
                HStack(spacing: 0) {
                    sidebar
                    Rectangle().fill(Studio.iron).frame(width: 1)
                        .ignoresSafeArea(.container, edges: .top)
                    content.frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea(.container, edges: .top)
                        .overlay(alignment: .bottom) {
                            // The full player carries its own transport.
                            if library.current != nil && !browser.page.showingNowPlaying {
                                playbackBar.padding(.horizontal, 20).padding(.bottom, 20)
                                    .transition(.opacity)
                            }
                        }
                        .animation(.smooth(duration: 0.3), value: browser.page.showingNowPlaying)
                }
            } else {
                VStack(spacing: 16) {
                    ProgressView()
                    Text("Connecting to library…")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let message = library.message {
                HStack(alignment: .top, spacing: 8) {
                    MacIcon("circle-alert").accessibilityHidden(true)
                    Text(message).textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(AppearanceColors.primary)
                .padding(16)
                .background(Studio.graphite)
                .accessibilityElement(children: .combine)
            }
        }
        .font(.system(size: 14))
        .tracking(-0.21)
        .foregroundStyle(AppearanceColors.primary)
        .background(Studio.graphite)
        .tint(Studio.signal)
        .frame(minWidth: 640, minHeight: 560)
        .syncstrTooltips()
        .navigationTitle(Text(verbatim: ""))
        .environmentObject(browser)
        .focusedSceneObject(library)
        .focusedSceneValue(\.showingNowPlaying, $browser.page.showingNowPlaying)
        .modifier(RestoreLibraryPage(library: library, page: $browser.page, windowID: windowID))
        .onChange(of: library.navigationID) {
            browser.search = ""
            expandedFolders = []
            queueSearch = ""
            albumScrollPosition = ScrollPosition(idType: String.self)
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .task { await library.restoreLibrary() }
        .onChange(of: browser.page.showingNowPlaying) {
            queueSearch = ""
            queueSelection = nil
        }
        .onChange(of: library.queue) { queueSelection = nil }
        .onChange(of: library.currentIndex) { queueSelection = nil }
        .onChange(of: queueSearch) {
            if let row = queueSelection, !queueRows.contains(where: { $0.offset == row }) { queueSelection = nil }
        }
        .onChange(of: showsOnboarding) { _, showing in if !showing { onboardingHost = nil } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await library.restoreLibrary() }
            if library.transfer.hasHostActivity { library.transfer.refreshConnection() }
        }
        .modifier(OfflineSaveRemoval(library: library))
        .onOpenURL { url in
            library.cancelFolderSetup()
            if showsOnboarding {
                if let onboardingHost { onboardingHost.input = .link(url) }
                else { onboardingHost = HostSetupRequest(input: .link(url)) }
            } else if let hostSetup { hostSetup.input = .link(url) }
            else { hostSetup = HostSetupRequest(input: .link(url)) }
        }
        .sheet(item: $artworkAlbum) { album in ArtworkPickerSheet(library: library, album: album) }
        .sheet(item: $bandcamp) { request in BandcampView(library: library, request: request) }
        .alert("Couldn't Restore the Artwork", isPresented: Binding(get: { artworkFailure != nil }, set: { if !$0 { artworkFailure = nil } })) {
            Button("OK") { artworkFailure = nil }
        } message: { Text(artworkFailure ?? "") }
        .sheet(item: $hostSetup) { request in
            HostConnectionView(transfer: library.transfer, request: request)
        }
    }

    private var showsOnboarding: Bool {
        library.folderSetup != nil || (!library.connected && !library.restoringSession)
    }

    private var rule: some View { Rectangle().fill(Studio.iron).frame(height: 1) }

    private var headerBack: (label: String, action: () -> Void)? {
        if browser.page.showingNowPlaying {
            return (String(localized: "Back to Library"), { browser.page.showingNowPlaying = false })
        }
        if browser.search.isEmpty, let albumID = browser.page.selectedAlbum {
            return (String(localized: "Back to Album"), {
                albumScrollPosition = ScrollPosition(id: albumID, anchor: .center)
                browser.page.selectedAlbum = nil
            })
        }
        return nil
    }

    private var searchPlaceholder: String {
        browser.page.showingNowPlaying || browser.page.selectedPlaylist != nil ? String(localized: "Search Songs") : String(localized: "Search \(browser.page.destination.title)")
    }

    private var contentHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 16) {
                if let back = headerBack {
                    Button(action: back.action) {
                        MacIcon("chevron-left").frame(width: 32, height: 32)
                    }
                    .buttonBorderShape(.circle)
                    .syncstrHelp(back.label)
                    .accessibilityLabel(back.label)
                } else if let host = library.transfer.hostConnection, browser.page.destination == .albums {
                    HStack(spacing: 8) {
                        MacIcon("layers").foregroundStyle(Studio.signal)
                        Text(host.name).lineLimit(1).syncstrHelp(host.name)
                    }.padding(.leading, 8)
                }
                Spacer(minLength: 0)
                if showingAlbumGrid {
                    if browser.page.destination != .recentlyAdded { albumSortMenu }
                }
                LibrarySearchField(text: browser.page.showingNowPlaying ? $queueSearch : $browser.search,
                                   placeholder: searchPlaceholder)
                    .frame(minWidth: 120, idealWidth: 240, maxWidth: 240)
                    .layoutPriority(-1)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 8)
        .frame(minHeight: 52)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    sidebarCaption("Library")
                    ForEach(LibraryDestination.allCases, id: \.self) { destination in
                        sidebarRow(Text(destination.title), icon: destination.icon,
                                   selected: browser.page.destination == destination && browser.page.selectedPlaylist == nil && !browser.page.showingNowPlaying) {
                            browser.navigate(destination)
                        }
                    }
                    sidebarCaption("Discover").padding(.top, 16)
                    sidebarRow(Text(verbatim: "Bandcamp"), icon: "music") { bandcamp = BandcampRequest() }
                        .accessibilityIdentifier("bandcamp-open")
                    sidebarRow(Text("Purchased Releases"), icon: "cloud-download") {
                        bandcamp = BandcampRequest(section: .collection)
                    }
                    if let folder = library.musicFolder {
                        sidebarCaption("This Mac").padding(.top, 16)
                        HStack(spacing: 8) {
                            MacIcon("folder").foregroundStyle(Studio.signal)
                            Text(folder.name).lineLimit(1).truncationMode(.middle).syncstrHelp(folder.access.url.path)
                            Spacer(minLength: 0)
                            Button {
                                library.showLibrarySettings = true
                                openSettings()
                            } label: { MacIcon("settings", size: 18).frame(width: 32, height: 32) }
                                .buttonStyle(.plain).foregroundStyle(Studio.fog)
                                .accessibilityLabel("Library Settings").syncstrHelp(String(localized: "Library Settings"))
                        }.padding(.leading, 8)
                    } else {
                        sidebarCaption("Playlists").padding(.top, 16)
                        playlistOutline
                    }
                }.padding(.horizontal, 8)
            }
            VStack(spacing: 8) {
                rule
                sidebarRow(library.refreshing ? Text("Refreshing…") : Text("Refresh Library"), icon: "refresh", action: library.reload)
                    .disabled(library.refreshing || library.transfer.retainsHostCatalog)
            }.padding(8)
        }
        .padding(.top, 20)
        .frame(width: 208)
        .background(Studio.carbon)
        .task { if library.musicFolder == nil { await library.refreshPlaylists() } }
        .onChange(of: browser.page.selectedPlaylist, initial: true) { _, id in
            if let id { expandedFolders.formUnion(library.playlists.ancestors(of: id)) }
        }
    }

    private func sidebarCaption(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
    }

    @ViewBuilder
    private var playlistOutline: some View {
        if let message = library.playlistMessage { sidebarNote(Text(verbatim: message)) }
        if library.playlists.isEmpty {
            sidebarNote(library.refreshingPlaylists ? Text("Syncing playlists…") : Text("No playlists."))
        }
        ForEach(library.playlistOutline.rows(expanding: expandedFolders)) { row in
            let document = row.document
            if document.kind == "folder" {
                let expanded = expandedFolders.contains(document.id)
                let toggle = { expandedFolders.formSymmetricDifference([document.id]) }
                sidebarRow(Text(verbatim: document.name), icon: "folder", depth: row.depth, expanded: expanded, action: toggle)
                    .syncstrHelp(document.name)
                    .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
                    .accessibilityAction(named: expanded ? Text("Collapse") : Text("Expand"), toggle)
            } else {
                sidebarRow(Text(verbatim: document.name), icon: "list", depth: row.depth,
                           selected: browser.page.selectedPlaylist == document.id && !browser.page.showingNowPlaying) {
                    browser.openPlaylist(document.id)
                }
                .syncstrHelp(document.name)
            }
        }
    }

    private func sidebarNote(_ text: Text) -> some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 20, height: 0)
            text.font(.system(size: 12)).foregroundStyle(Studio.fog)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
    }

    private func sidebarRow(_ title: Text, icon: String, depth: Int = 0, expanded: Bool? = nil, selected: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                MacIcon(icon)
                title.lineLimit(1)
                if let expanded {
                    Spacer(minLength: 0)
                    MacIcon("chevron-left", size: 16).rotationEffect(.degrees(expanded ? -90 : 180))
                }
            }
                // Icon width plus gap, so a child's icon sits under its folder's label.
                .padding(.leading, 28 * CGFloat(depth))
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .padding(.horizontal, 8)
                .background(selected ? Studio.graphite : Color.clear)
                .foregroundStyle(selected ? Studio.signal : AppearanceColors.primary)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var content: some View {
        VStack(spacing: 0) {
            contentHeader
            ZStack {
                libraryContent
                    .opacity(browser.page.showingNowPlaying ? 0 : 1)
                    .allowsHitTesting(!browser.page.showingNowPlaying)
                    .accessibilityHidden(browser.page.showingNowPlaying)
                // The player rises over the library from the floating bar it replaces.
                if browser.page.showingNowPlaying {
                    nowPlaying.background(AppearanceColors.content)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                        // Without this, the library covers the player while it closes.
                        .zIndex(1)
                }
            }
        }
    }

    @ViewBuilder
    private var libraryContent: some View {
        if browser.search.isEmpty, let albumID = browser.page.selectedAlbum,
                  let album = library.album(id: albumID) {
            albumDetail(album)
        } else if let playlist = openPlaylist {
            playlistDetail(playlist).id(playlist.id)
        } else {
            switch browser.page.destination {
            case .recentlyAdded, .albums, .hiddenAlbums: albums
            case .artists: artists
            case .songs: songs
            }
        }
    }

    private static let gridColumns = [GridItem(.adaptive(minimum: 196), spacing: 20, alignment: .top)]

    private var albums: some View {
        ScrollView {
            LazyVGrid(columns: Self.gridColumns, alignment: .leading, spacing: 32) {
                if browser.page.destination == .recentlyAdded {
                    ForEach(browser.visibleRecentlyAddedSections) { section in
                        Section {
                            albumGridItems(section.albums)
                        } header: {
                            if let month = section.month {
                                gridHeader(Text(month, format: .dateTime.year().month(.wide)))
                            } else { gridHeader(Text("Date Added Unknown")) }
                        }
                    }
                } else { albumGridItems(browser.visibleAlbums) }
            }.scrollTargetLayout().padding(32)
            if browser.visibleAlbums.isEmpty {
                (browser.search.isEmpty ? Text("No albums.") : Text("No matching albums."))
                    .foregroundStyle(Studio.fog).padding(32)
            }
        }
        .scrollPosition($albumScrollPosition)
        .safeAreaPadding(.bottom, 120)
    }

    private func albumGridItems(_ albums: [Album]) -> some View {
        ForEach(albums) { album in
            gridCard(title: album.title, subtitle: album.artist, openLabel: "Open Album",
                     open: { browser.openAlbum(album.id) }, menu: { artworkMenu(album) }) { Artwork(url: artworkURL(album.coverArt), radius: ArtworkRadius.grid) }
                .id(album.id)
        }
    }

    @ViewBuilder
    private func artworkMenu(_ album: Album) -> some View {
        Button("Find on Bandcamp…") {
            bandcamp = BandcampRequest(page: BandcampPage.search("\(album.artist) \(album.title)"))
        }
        if library.canChooseArtwork {
            Button("Change Artwork…") { artworkAlbum = album }
            if library.hasChosenArtwork(album.id) {
                Button("Revert to Automatic Artwork") {
                    Task {
                        do { try await library.transfer.chooseAlbumArtwork(album.id, image: nil) }
                        catch { artworkFailure = ArtworkChangeFailure.message(error) }
                    }
                }
            }
        }
    }

    private func gridHeader(_ title: Text) -> some View {
        title.font(.headline).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    private func gridCard<Cover: View, MenuItems: View>(title: String, subtitle: String, openLabel: LocalizedStringKey,
                                                        open: @escaping () -> Void,
                                                        @ViewBuilder menu: () -> MenuItems = { EmptyView() },
                                                        @ViewBuilder cover: () -> Cover) -> some View {
        let menuItems = menu()
        return Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                cover()
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 15, weight: .bold)).lineLimit(2)
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(Studio.fog).lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .syncstrHelp("\(title)\n\(subtitle)")
        .accessibilityLabel("\(title), \(subtitle)")
        .accessibilityAction(named: Text(openLabel), open)
        .contextMenu { Button(openLabel, action: open); menuItems }
    }

    private var showingAlbumGrid: Bool {
        !browser.page.showingNowPlaying && browser.page.selectedPlaylist == nil
            && (browser.page.destination == .recentlyAdded || browser.page.destination == .albums || browser.page.destination == .hiddenAlbums)
            && (browser.page.selectedAlbum == nil || !browser.search.isEmpty)
    }

    private var albumSortMenu: some View {
        Menu {
            Picker("Sort By", selection: $library.albumSortField) {
                Text("Title").tag(AlbumSortField.title)
                Text("Artist").tag(AlbumSortField.artist)
            }
            .pickerStyle(.inline)
            Divider()
            Picker("Order", selection: $library.albumSortDescending) {
                Text("Ascending").tag(false)
                Text("Descending").tag(true)
            }
            .pickerStyle(.inline)
        } label: {
            Image("album-sort").resizable().renderingMode(.template)
                .frame(width: 24, height: 24)
        }
        .menuIndicator(.hidden)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .syncstrHelp(String(localized: "Sort"))
        .accessibilityLabel("Sort")
    }

    private var openPlaylist: PlaylistDocument? {
        browser.page.selectedPlaylist.flatMap { id in library.playlists.first { $0.id == id } }
    }

    private func playlistRows(_ document: PlaylistDocument) -> [PlaylistRow] {
        var rows: [PlaylistRow] = []
        var queued = 0
        for (number, item) in document.items.enumerated() {
            let track = library.playlistTrack(item)
            rows.append(PlaylistRow(item: item, number: number, track: track, queueIndex: track == nil ? nil : queued))
            if track != nil { queued += 1 }
        }
        return rows
    }

    private func playlistDetail(_ document: PlaylistDocument) -> some View {
        let rows = playlistRows(document)
        let playable = rows.compactMap(\.track)
        let conflict = library.playlistConflicts.contains(document.id)
        let unplayable = rows.count - playable.count
        let count = unplayable == 0 ? String(localized: "\(rows.count) tracks") : String(localized: "\(rows.count) tracks · \(unplayable) unplayable")
        return detailPage(title: document.name, tracks: playable, scope: "playlist:" + document.id,
                          shuffleLabel: "Shuffle Playlist", actionsEnabled: !conflict && !playable.isEmpty) {
            PlaylistCover(urls: library.playlistCovers(document))
        } details: {
            Text(count).font(.system(size: 12)).foregroundStyle(Studio.fog)
            if document.kind == "snapshot" {
                Text("A snapshot of the tracks at import time. Automatic updates from rules aren't supported.")
                    .font(.system(size: 12)).foregroundStyle(Studio.fog)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if conflict {
                Text("This playlist has conflicting imports. It can't be played until the conflict is resolved.")
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            }
        } rows: { wide in
            playlistTrackList(rows, playable: playable, blocked: conflict, showArtist: wide)
        }
    }

    private func playlistTrackList(_ rows: [PlaylistRow], playable: [Track], blocked: Bool, showArtist: Bool) -> some View {
        let shown = browser.search.isEmpty ? rows : rows.filter { row in
            let artist = (row.track != nil ? row.track?.artist : row.item.artist) ?? unknownArtist
            return (row.track?.title ?? row.item.title).localizedStandardContains(browser.search)
                || artist.localizedStandardContains(browser.search)
        }
        return VStack(alignment: .leading, spacing: 0) {
            LazyVStack(spacing: 0) {
                ForEach(shown) { row in
                    Group {
                        if let track = row.track, let queueIndex = row.queueIndex {
                            MacTrackRow(library: library, track: track, index: row.number,
                                        play: { library.playPlaylist(playable, at: queueIndex) }, showArtist: showArtist)
                        } else {
                            unplayableRow(row, showArtist: showArtist)
                        }
                    }
                    .opacity(blocked || row.track == nil ? 0.5 : 1)
                    .overlay(alignment: .bottom) { rule }
                }
            }
            .disabled(blocked)
            if shown.isEmpty && !rows.isEmpty { Text("No matching songs.").foregroundStyle(Studio.fog).padding(.top, 12) }
        }
    }

    private func unplayableRow(_ row: PlaylistRow, showArtist: Bool) -> some View {
        let artist = row.item.artist ?? unknownArtist
        return HStack(spacing: 16) {
            HStack(spacing: 16) {
                Text(verbatim: "\(row.number + 1)").foregroundStyle(Studio.fog).frame(width: 24)
                Text(row.item.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if showArtist {
                    Text(artist).foregroundStyle(Studio.fog).font(.system(size: 12)).lineLimit(1)
                        .frame(width: 280, alignment: .leading)
                }
                Color.clear.frame(width: 40)
            }.frame(maxWidth: .infinity, minHeight: 48)
            Color.clear.frame(width: MacTrackRow.saveStatusColumnWidth)
            Color.clear.frame(width: 32, height: 32)
        }
        .font(.system(size: 14))
        .padding(.horizontal, 8)
        .syncstrHelp("\(row.item.title)\n\(artist)\n" + String(localized: "Unplayable"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.item.title), \(artist), \(String(localized: "Unplayable"))")
    }

    private func albumDetail(_ album: Album) -> some View {
        detailPage(title: album.title, tracks: album.tracks, scope: "album:" + album.id,
                   shuffleLabel: "Shuffle Album") {
            Artwork(url: artworkURL(album.coverArt), radius: ArtworkRadius.grid).contextMenu { artworkMenu(album) }
        } details: {
            if album.detailArtist == "V.A." && library.musicFolder == nil {
                Text(verbatim: "V.A.").font(.system(size: 20)).foregroundStyle(Studio.fog)
            } else {
                Button { browser.showArtist(album.artist) } label: {
                    Text(album.detailArtist ?? album.artist).font(.system(size: 20)).foregroundStyle(Studio.signal)
                }.buttonStyle(.plain)
            }
            Text("\(album.tracks.count) tracks").font(.system(size: 12)).foregroundStyle(Studio.fog)
        } rows: { wide in
            trackRows(album.tracks, showArtist: wide)
        }
    }

    private func detailPage<Cover: View, Details: View, Rows: View>(
        title: String, tracks: [Track], scope: String, shuffleLabel: LocalizedStringKey, actionsEnabled: Bool = true,
        @ViewBuilder cover: @escaping () -> Cover,
        @ViewBuilder details: @escaping () -> Details,
        @ViewBuilder rows: @escaping (_ wide: Bool) -> Rows
    ) -> some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    let wide = geometry.size.width >= 640
                    let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 32))
                                      : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
                    layout {
                        cover().frame(width: wide ? 272 : 200, height: wide ? 272 : 200)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title).font(.system(size: 28, weight: .bold))
                                .textSelection(.enabled)
                                .padding(.top, wide ? 48 : 0)
                                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                            details()
                            Spacer(minLength: 20)
                            detailActions(tracks, scope: scope, shuffleLabel: shuffleLabel)
                                .disabled(!actionsEnabled)
                        }.frame(minHeight: wide ? 272 : nil, alignment: .topLeading)
                        if wide { Spacer(minLength: 0) }
                    }
                    rows(wide)
                }.padding(32)
            }.safeAreaPadding(.bottom, 120)
        }
    }

    private var artists: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(browser.artists, id: \.self) { artist in
                            Button { browser.page.selectedArtist = artist } label: {
                                HStack(spacing: 8) {
                                    Artwork(url: artworkURL(library.albums(for: artist).first?.coverArt), radius: 18)
                                        .frame(width: 36, height: 36)
                                    Text(artist).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8).frame(height: 52)
                                .background(browser.page.selectedArtist == artist ? Studio.button : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                                .foregroundStyle(browser.page.selectedArtist == artist ? Color.white : AppearanceColors.primary)
                            }.buttonStyle(.plain)
                                .accessibilityAddTraits(browser.page.selectedArtist == artist ? .isSelected : [])
                                .syncstrHelp(artist)
                        }
                    }.padding(8)
                }
                .frame(width: geometry.size.width >= 800 ? 300 : 180)
                .safeAreaPadding(.bottom, 120)
                Rectangle().fill(Studio.iron).frame(width: 1)
                if let artist = browser.page.selectedArtist {
                    artistDetail(artist)
                } else {
                    Text("Select an Artist").font(.system(size: 20, weight: .semibold))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func artistDetail(_ artist: String) -> some View {
        let albums = library.albums(for: artist)
        let tracks = library.tracks(for: artist)
        return GeometryReader { geometry in
            let compact = geometry.size.width < 420
            let margin: CGFloat = compact ? 16 : 32
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 32) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(artist).font(.system(size: 30, weight: .bold)).accessibilityAddTraits(.isHeader)
                        Text("\(albums.count) albums, \(tracks.count) tracks")
                            .font(.system(size: 12)).foregroundStyle(Studio.fog)
                        HStack(spacing: 16) {
                            Button("Find Releases on Bandcamp…") {
                                bandcamp = BandcampRequest(page: BandcampPage.search(artist), artist: artist)
                            }
                            Button("Find Releases Not in Your Library…") {
                                bandcamp = BandcampRequest(section: .releases, artist: artist)
                            }
                        }.buttonStyle(.link)
                    }
                    ForEach(albums) { album in
                        let songs = library.musicFolder != nil && album.artist == artist
                            ? album.tracks : album.tracks.filter { ($0.artist ?? unknownArtist) == artist }
                        let wide = geometry.size.width >= 480
                        let layout = wide ? AnyLayout(HStackLayout(alignment: .center, spacing: 20))
                                          : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
                        VStack(alignment: .leading, spacing: 20) {
                            layout {
                                Artwork(url: artworkURL(album.coverArt), radius: ArtworkRadius.grid)
                                    .frame(width: min(184, max(120, geometry.size.width - margin * 2)))
                                VStack(alignment: .leading, spacing: 32) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        artistAlbumTitle(album)
                                        Text("\(songs.count) tracks").font(.system(size: 14)).foregroundStyle(Studio.fog)
                                    }
                                    artistAlbumActions(album, songs: songs)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            // Virtualize albums, keeping each visible album's height stable.
                            VStack(spacing: 0) {
                                trackRowContents(songs, showArtist: false, compact: compact,
                                                 showsDuration: geometry.size.width >= 300)
                            }
                        }
                    }
                }.padding(.horizontal, margin).padding(.vertical, 32)
            }.safeAreaPadding(.bottom, 120)
        }
    }

    private func artistAlbumTitle(_ album: Album) -> some View {
        Button { browser.openAlbum(album.id) } label: {
            Text(album.title).font(.system(size: 23, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
        }.buttonStyle(.plain)
    }

    private func artistAlbumActions(_ album: Album, songs: [Track]) -> some View {
        // A save covers the whole album, so offer it only when the artist's songs are the album.
        detailActions(songs, scope: "album:" + album.id, shuffleLabel: "Shuffle Album",
                      offersSave: songs.map(\.id) == album.tracks.map(\.id))
            .disabled(songs.isEmpty)
    }

    private func detailActions(_ tracks: [Track], scope: String, shuffleLabel: LocalizedStringKey,
                               offersSave: Bool = true) -> some View {
        HStack(spacing: 8) {
            Button { library.startAlbum(tracks, shuffled: true) } label: {
                Image(systemName: "shuffle").frame(width: 36, height: 36)
                    .background(Studio.control, in: Circle()).contentShape(Circle())
            }
            .buttonStyle(.plain).foregroundStyle(AppearanceColors.primary)
            .accessibilityLabel(shuffleLabel)
            playButton(tracks)
            if library.showsOfflineSaveControls && offersSave {
                OfflineSaveControls(library: library, tracks: tracks, scope: scope, iconOnly: true)
                    .frame(width: 36, height: 36).background(Studio.control, in: Circle())
            }
        }
    }

    private var songs: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 640
            let tracks = browser.visibleTracks
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            MacTrackRow(library: library, track: track, index: index,
                                        play: { library.play(track, in: tracks) }, showArtist: wide,
                                        showAlbum: wide, dense: true, striped: index.isMultiple(of: 2))
                        }
                    } header: {
                        HStack(spacing: 16) {
                            Text("Title").frame(maxWidth: .infinity, alignment: .leading)
                            if wide {
                                Text("Artist").frame(maxWidth: .infinity, alignment: .leading)
                                Text("Album").frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Text("Time").frame(width: 40, alignment: .trailing)
                            Color.clear.frame(width: MacTrackRow.saveStatusColumnWidth)
                            Color.clear.frame(width: 32)
                        }.font(.system(size: 12)).foregroundStyle(Studio.fog)
                            .padding(.horizontal, 8).frame(height: 32).background(Studio.graphite)
                    }
                }.padding(.horizontal, 32).padding(.top, 20)
                if tracks.isEmpty { Text("No matching songs.").foregroundStyle(Studio.fog).padding(32) }
            }.safeAreaPadding(.bottom, 120)
        }
    }

    private func trackRows(_ tracks: [Track], showArtist: Bool = true) -> some View {
        LazyVStack(spacing: 0) {
            trackRowContents(tracks, showArtist: showArtist)
        }
    }

    private func trackRowContents(_ tracks: [Track], showArtist: Bool, compact: Bool = false,
                                  showsDuration: Bool = true) -> some View {
        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
            MacTrackRow(library: library, track: track, index: index,
                        play: {
                            if library.musicFolder != nil, library.current?.id == track.id { library.togglePlayback() }
                            else { library.play(track, in: tracks) }
                        }, showArtist: showArtist, compact: compact, showsDuration: showsDuration)
                .overlay(alignment: .bottom) { rule }
        }
    }

    private func playButton(_ tracks: [Track]) -> some View {
        let controlsCurrent = library.controlsAlbum(tracks)
        let pause = controlsCurrent && (library.playing || library.loading)
        return Button {
            if controlsCurrent { library.togglePlayback() }
            else { library.startAlbum(tracks) }
        } label: {
            HStack(spacing: 8) {
                MacIcon(pause ? "filled-pause" : "filled-play", size: 18)
                (pause ? Text("Pause") : Text("Play")).font(.system(size: 14))
            }
                .frame(width: 112, height: 36)
                .background(Studio.button, in: Capsule())
                .foregroundStyle(.white)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(tracks.isEmpty)
    }

    private var nowPlaying: some View {
        ScrollViewReader { proxy in
            nowPlayingLayout.background(QueueKeyMonitor { handleQueueKey($0, proxy: proxy) })
        }
    }

    private func handleQueueKey(_ key: QueueKey, proxy: ScrollViewProxy) -> Bool {
        // The view stays in the window while it animates out.
        guard browser.page.showingNowPlaying else { return false }
        let visible = queueRows.map(\.offset)
        switch key {
        case .play:
            guard let queueSelection, visible.contains(queueSelection) else { return false }
            playFromQueue(queueSelection)
        case .next, .previous:
            guard let row = QueueKey.move(key == .next ? 1 : -1, from: queueSelection,
                                          current: library.currentIndex, in: visible) else { return false }
            queueSelection = row
            proxy.scrollTo(row)
            let track = library.queue[row]
            AccessibilityNotification.Announcement("\(track.title), \(track.artist ?? unknownArtist)").post()
        }
        return true
    }

    private func playFromQueue(_ index: Int) {
        queueSelection = nil
        library.playQueue(at: index)
    }

    private var nowPlayingLayout: some View {
        GeometryReader { geometry in
            if let current = library.current {
                // The cover gives way to the controls, so a long title or a
                // playback failure stays on screen: 40 for the padding, 20 for the gap.
                let artwork = min(400, max(160, geometry.size.height - 60 - deckControlsHeight))
                // Wide content places the queue beside the player; narrow
                // content stacks them in one scrolling column.
                if geometry.size.width >= 800 {
                    let compact = geometry.size.width < 900
                    HStack(alignment: .top, spacing: compact ? 32 : 48) {
                        ScrollView { nowPlayingDeck(current, artwork: artwork).padding(.vertical, 20) }
                            .frame(width: 400)
                        ScrollView { nowPlayingQueue(compact: compact).padding(.vertical, 20) }
                    }
                    .padding(.horizontal, 32)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 32) {
                            nowPlayingDeck(current, artwork: min(artwork, 240)).frame(maxWidth: 400)
                                .frame(maxWidth: .infinity)
                            nowPlayingQueue()
                        }.padding(32)
                    }
                }
            }
        }
    }

    private func nowPlayingDeck(_ current: Track, artwork: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Artwork(url: artworkURL(current.coverArt), radius: ArtworkRadius.player)
                .frame(width: artwork, height: artwork)
                .frame(maxWidth: .infinity)
            nowPlayingControls(current)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { deckControlsHeight = $0 }
        }
    }

    private func nowPlayingControls(_ current: Track) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(current.title).font(.system(size: 30, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text(verbatim: "\(current.artist ?? unknownArtist)  ·  \(current.albumDisplayTitle)")
                    .font(.system(size: 17)).foregroundStyle(Studio.fog)
            }
            .lineLimit(2)
            .syncstrHelp("\(current.title)\n\(current.artist ?? unknownArtist)")
            seeking
            HStack(spacing: 0) {
                deckButton(String(localized: "Shuffle"), action: { library.setShuffle(!library.shuffled) }) {
                    Image(systemName: "shuffle")
                        .foregroundStyle(library.shuffled ? Studio.signal : AppearanceColors.primary)
                }
                .accessibilityAddTraits(library.shuffled ? .isSelected : [])
                Spacer(minLength: 8)
                deckButton(String(localized: "Previous Song"), fill: .clear, action: library.previous) { MacIcon("filled-skip-back", size: 28) }
                    .disabled(!library.canGoPrevious)
                Spacer(minLength: 8)
                deckButton(library.loading ? String(localized: "Play") : library.playbackAction, size: 60, fill: Studio.button,
                           action: library.togglePlayback) {
                    MacIcon(!library.loading && library.playing ? "filled-pause" : "filled-play", size: 32)
                        .foregroundStyle(.white)
                }
                .disabled(library.loading)
                Spacer(minLength: 8)
                deckButton(String(localized: "Next Song"), fill: .clear, action: library.next) { MacIcon("filled-skip-forward", size: 28) }
                    .disabled(!library.canGoNext)
                Spacer(minLength: 8)
                deckButton(String(localized: "Repeat: \(library.repeatMode.title)"), action: { library.repeatMode = library.repeatMode.next }) {
                    MacIcon("repeat")
                        .foregroundStyle(library.repeatMode == .off ? AppearanceColors.primary : Studio.signal)
                        .overlay(alignment: .topTrailing) {
                            if library.repeatMode == .one {
                                Text("1").font(.system(size: 10, weight: .bold)).foregroundStyle(Studio.signal)
                                    .offset(x: 6, y: -6)
                            }
                        }
                }
                .accessibilityLabel("Repeat")
                .accessibilityValue(library.repeatMode.title)
            }
            HStack(spacing: 8) {
                MacIcon("volume").foregroundStyle(Studio.fog)
                Slider(value: Binding(
                    get: { library.volume }, set: { library.setVolume($0) }
                ), in: 0...1) { Text("Volume") }
                    .labelsHidden()
                    .frame(width: 180)
            }
            .frame(maxWidth: .infinity)
            // The floating player, which shows progress elsewhere, is hidden on this page.
            if library.loading {
                ProgressView(library.playbackLoadingLabel).controlSize(.small).frame(maxWidth: .infinity)
            }
            if let failure = library.playbackFailure {
                Text(failure).foregroundStyle(Studio.fog)
                Button("Try Again", action: library.resumePlayback)
                if let id = library.failedDiagnosticID {
                    PlaybackDiagnosticCopyButton(attemptID: id, recorder: library.diagnostics).id(id)
                }
            }
        }
    }

    private func deckButton<Label: View>(_ title: String, size: CGFloat = 36, fill: Color = Studio.carbon,
                                         action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            label().frame(width: size, height: size).background(fill, in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .syncstrHelp(title)
    }

    private var queueRows: [(offset: Int, element: Track)] {
        Array(library.queue.enumerated()).filter { _, track in
            queueSearch.isEmpty || track.title.localizedStandardContains(queueSearch)
                || (track.artist ?? unknownArtist).localizedStandardContains(queueSearch)
        }
    }

    private func nowPlayingQueue(compact: Bool = false) -> some View {
        let rows = queueRows
        return LazyVStack(alignment: .leading, spacing: 0) {
            Text("\(library.queue.count) tracks").font(.system(size: 13)).foregroundStyle(Studio.fog)
                .padding(.horizontal, 8).padding(.bottom, 16)
            ForEach(rows, id: \.offset) { index, track in
                MacTrackRow(library: library, track: track, index: index, play: { playFromQueue(index) },
                            showArtist: false, showsCover: true, isCurrent: library.currentIndex == index,
                            keyboardSelected: queueSelection == index, compact: compact)
                    .overlay(alignment: .bottom) {
                        if library.currentIndex != index && queueSelection != index { rule }
                    }
            }
            if rows.isEmpty && !queueSearch.isEmpty {
                Text("No matching songs.").foregroundStyle(Studio.fog).padding(8)
            }
        }
    }

    private func artworkURL(_ id: String?) -> URL? {
        id.flatMap { library.artworkURL(for: $0) }
    }

    private var playbackBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                playbackTitle.frame(width: 232)
                transport
                miniSeeking.frame(minWidth: 160)
            }.padding(.horizontal, 16).padding(.vertical, 8)
                .frame(maxWidth: 704).frame(height: 72)
            HStack(spacing: 16) {
                playbackTitle
                transport
            }.padding(.horizontal, 16).padding(.vertical, 8).frame(height: 72)
        }
        .foregroundStyle(.primary)
        .glassEffect(.regular, in: Capsule())
    }

    private var miniSeeking: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text(playbackTime(library.position))
                Spacer(minLength: 0)
                Text("−" + playbackTime(max(0, library.duration - library.position)))
            }.font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
            playbackSlider.controlSize(.small).tint(.primary)
        }
    }

    private var playbackTitle: some View {
        Button { browser.page.showingNowPlaying = true } label: {
            HStack(spacing: 8) {
                Artwork(url: artworkURL(library.current?.coverArt)).frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 4) {
                    (library.current.map { Text(verbatim: $0.title) } ?? Text("Choose a Song")).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    Text(verbatim: library.loading ? library.playbackLoadingLabel : library.playbackFailure != nil ? String(localized: "Can't play. View details.") : library.current?.artist ?? "")
                        .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if library.loading { ProgressView().controlSize(.small) }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(library.current == nil)
            .accessibilityLabel(library.current.map { String(localized: "Open Now Playing for \($0.title)") } ?? String(localized: "Choose a Song"))
    }

    private var transport: some View {
        HStack(spacing: 8) {
            Button(action: library.previous) { MacIcon("filled-skip-back").frame(width: 32, height: 32).contentShape(Rectangle()) }
                .disabled(!library.canGoPrevious).accessibilityLabel("Previous Song").syncstrHelp(String(localized: "Previous Song"))
            Button(action: library.togglePlayback) {
                MacIcon(!library.loading && library.playing ? "filled-pause" : "filled-play", size: 24)
                    .frame(width: 32, height: 32).contentShape(Rectangle())
            }.disabled(library.current == nil || library.loading)
                .accessibilityLabel(library.loading ? String(localized: "Play") : library.playbackAction)
                .syncstrHelp(library.loading ? String(localized: "Play") : library.playbackAction)
            Button(action: library.next) { MacIcon("filled-skip-forward").frame(width: 32, height: 32).contentShape(Rectangle()) }
                .disabled(!library.canGoNext).accessibilityLabel("Next Song").syncstrHelp(String(localized: "Next Song"))
        }.buttonStyle(.plain).fixedSize()
    }

    private var seeking: some View {
        VStack(spacing: 4) {
            playbackSlider
            HStack(spacing: 8) {
                Text(playbackTime(library.position))
                Spacer(minLength: 0)
                Text("−" + playbackTime(max(0, library.duration - library.position)))
            }.font(.system(size: 12)).monospacedDigit().foregroundStyle(Studio.fog)
        }
    }

    private var playbackSlider: some View {
        Slider(value: Binding(get: { min(library.position, max(library.duration, 1)) },
                              set: { library.seek(to: $0) }), in: 0...max(library.duration, 1))
            .disabled(!library.canSeek)
            .accessibilityLabel("Playback Position")
            .accessibilityValue(Text(verbatim: "\(playbackTime(library.position)) / \(playbackTime(library.duration))"))
            .syncstrHelp("\(playbackTime(library.position)) / \(playbackTime(library.duration))")
    }
}

private var unknownArtist: String { String(localized: "Unknown Artist", comment: "Artist name when the track has none.") }

private func playbackTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let value = Int(seconds)
    return String(format: "%d:%02d", value / 60, value % 60)
}

// Read hover state only in the two decorations, outside the track's content and menu.
private struct TrackHoverDecoration<Content: View>: View {
    @Binding var hovered: Bool
    @ViewBuilder var decoration: (Bool) -> Content

    var body: some View { decoration(hovered) }
}

private struct MacTrackRow: View {
    static let saveStatusColumnWidth: CGFloat = 56

    @ObservedObject var library: Library
    @EnvironmentObject private var browser: LibraryBrowser
    let track: Track
    let index: Int
    let play: () -> Void
    let showArtist: Bool
    var showAlbum = false
    var dense = false
    var striped = false
    var showsCover = false
    /// The queue decides this by position, because a track can be queued more than once.
    var isCurrent: Bool?
    var keyboardSelected = false
    /// Gives the title the space of wide gaps and of the save column.
    var compact = false
    var showsDuration = true
    @State private var isHovered = false

    private func stateLabel(_ state: OfflineSaveRequest.State) -> LocalizedStringKey {
        switch state {
        case .wifi: "Waiting for Wi-Fi"
        case .saving: "Saving"
        case .failed: "Save Failed"
        case .cancelled: "Save Cancelled"
        default: "Waiting for Connection"
        }
    }

    var body: some View {
        let selected = isCurrent ?? (library.current?.id == track.id)
        let accentSelection = selected && !dense
        let secondary = accentSelection ? Color.white : Studio.fog
        let gap: CGFloat = compact ? 8 : 16
        return HStack(spacing: gap) {
            Button(action: play) {
                HStack(spacing: gap) {
                    if !dense {
                        TrackHoverDecoration(hovered: $isHovered) { hovered in
                            if selected || hovered {
                                MacIcon("filled-play").foregroundStyle(accentSelection ? Color.white : Studio.signal)
                            }
                            else { Text(verbatim: "\(index + 1)").foregroundStyle(Studio.fog) }
                        }.frame(width: 24).accessibilityHidden(true)
                    }
                    if showsCover {
                        Artwork(url: track.coverArt.flatMap { library.artworkURL(for: $0) }, radius: ArtworkRadius.queue)
                            .frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).font(.system(size: 15, weight: .medium))
                            Text(track.artist ?? unknownArtist).font(.system(size: 13)).foregroundStyle(secondary)
                        }
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(track.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if showArtist {
                        Text(track.artist ?? unknownArtist).foregroundStyle(secondary)
                            .font(.system(size: showAlbum ? 14 : 12)).lineLimit(1)
                            .frame(width: showAlbum ? nil : 280, alignment: .leading)
                            .frame(maxWidth: showAlbum ? .infinity : nil, alignment: .leading)
                    }
                    if showAlbum {
                        Text(track.albumDisplayTitle).foregroundStyle(secondary)
                            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if showsDuration {
                        Text(playbackTime(track.duration ?? 0)).monospacedDigit().foregroundStyle(secondary)
                            .font(.system(size: 12))
                            .frame(width: 40, alignment: .trailing)
                    }
                }.frame(maxWidth: .infinity, minHeight: dense ? 32 : showsCover ? 64 : 48).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("\(track.title), \(track.artist ?? unknownArtist), \(playbackTime(track.duration ?? 0))")
                .accessibilityAddTraits(selected ? .isSelected : [])
            // Queue and compact rows have no save column, so the title keeps the
            // space; a pending save still shows beside the duration.
            if showsCover || compact {
                saveStatus.fixedSize()
            } else {
                ZStack(alignment: .leading) {
                    Color.clear
                    saveStatus
                }
                .frame(width: Self.saveStatusColumnWidth)
            }
            Menu {
                Button("Play", action: play)
                if library.showsOfflineSaveControls {
                    if library.isLocalCopyRemovalPending(track) {
                        Text("Waiting to Remove Saved Copy")
                    } else if let request = library.saveRequest(for: [track], scope: "track:" + track.id),
                       [.waiting, .wifi, .saving].contains(request.state) {
                        Button(request.trackCount > 1 ? String(localized: "Cancel Album Save") : String(localized: "Cancel Saving")) { library.transfer.cancelSave(request) }
                    } else if let failed = library.saveRequest(for: [track], scope: "track:" + track.id), failed.state == .failed {
                        if let failure = failed.trackFailures[track.id] { Text(failure) }
                        Button("Retry Saving") { Task { await library.transfer.requestSave([track], scope: "track:" + track.id) } }
                    } else if library.localFiles[track.id] == nil {
                        Button("Save to This Device") { Task { await library.transfer.requestSave([track], scope: "track:" + track.id) } }
                    }
                    if library.canRemoveLocalCopy(track) && !library.isLocalCopyRemovalPending(track) {
                        Button("Remove from This Device", role: .destructive) { library.localCopiesToRemove = [track] }.disabled(library.transfer.busy)
                    }
                }
                Button("Show Album") { browser.openAlbum(track.albumKey) }
                Button("Show Artist") { browser.showArtist(track.artist ?? unknownArtist) }
            } label: { Text("More Actions for \(track.title)").hidden().frame(width: 32, height: 32) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 32, height: 32)
            .overlay { MacIcon("dots").foregroundStyle(secondary).allowsHitTesting(false) }
            .accessibilityLabel("More Actions for \(track.title)")
        }
        .font(.system(size: 14))
        .foregroundStyle(accentSelection ? Color.white : selected && dense ? Studio.signal : AppearanceColors.primary)
        .padding(.horizontal, 8)
        .background {
            TrackHoverDecoration(hovered: $isHovered) { hovered in
                let shape = RoundedRectangle(cornerRadius: dense ? 4 : 10)
                shape
                    .fill(selected ? (dense ? Studio.control : Studio.button)
                          : hovered || keyboardSelected ? Studio.control
                          : striped ? Studio.carbon : Color.clear)
                    .overlay {
                        if keyboardSelected {
                            // On the accent fill, a white outline inside the edge stays visible.
                            shape.inset(by: selected ? 3 : 0).strokeBorder(selected ? Color.white : Studio.signal, lineWidth: 2)
                        }
                    }
            }
        }
        .onHover { isHovered = $0 }
        .syncstrHelp("\(track.title)\n\(track.artist ?? unknownArtist)")
    }

    @ViewBuilder private var saveStatus: some View {
        Group {
            if library.showsOfflineSaveControls, let request = library.saveRequest(for: [track], scope: "track:" + track.id),
               request.state != .complete && !library.hasManagedCopy(track) {
                Group {
                    if compact {
                        // MacIcon hides itself from VoiceOver, which would drop the label.
                        MacIcon([.failed, .cancelled].contains(request.state) ? "circle-alert" : "cloud-download", size: 16)
                            .accessibilityHidden(false).accessibilityLabel(stateLabel(request.state))
                    } else {
                        Text(stateLabel(request.state))
                    }
                }
                    .syncstrHelp(request.trackFailures[track.id] ?? String(localized: "You can cancel or retry from the save actions."), detail: true)
            } else if library.localFiles[track.id] != nil {
                if showsCover || compact {
                    MacIcon("circle-check", size: 16).accessibilityHidden(false).accessibilityLabel("Saved")
                        .syncstrHelp(String(localized: "Saved"))
                } else {
                    Text("Saved")
                }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}

/// Reads the queue keys while its window has them and no text field is being edited.
private struct QueueKeyMonitor: NSViewRepresentable {
    let handle: (QueueKey) -> Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.handle = handle }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.removeMonitor() }

    final class MonitorView: NSView {
        var handle: (QueueKey) -> Bool = { _ in false }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      // Text editing and a focused slider keep their own arrow keys.
                      !(window.firstResponder is NSText), !(window.firstResponder is NSControl),
                      let key = QueueKey(event), self.handle(key) else { return event }
                return nil
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

private struct LibrarySearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = ClickFocusedSearchField()
        if #available(macOS 26.0, *) {
            field.controlSize = .extraLarge
        } else {
            field.controlSize = .large
        }
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.search(_:))
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        if field.stringValue != text { field.stringValue = text }
    }

    static func dismantleNSView(_ field: NSSearchField, coordinator: Coordinator) {
        (field as? ClickFocusedSearchField)?.removeClickMonitor()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSearchField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 280, height: nsView.intrinsicContentSize.height)
    }

    final class Coordinator: NSObject {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        @objc func search(_ field: NSSearchField) { text.wrappedValue = field.stringValue }
    }
}

private final class ClickFocusedSearchField: NSSearchField {
    private var handlingClick = false
    private var clickMonitor: Any?

    override var acceptsFirstResponder: Bool { handlingClick }

    override func mouseDown(with event: NSEvent) {
        handlingClick = true
        defer { handlingClick = false }
        super.mouseDown(with: event)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeClickMonitor()
        guard window != nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let window = self.window, event.window === window,
                  self.currentEditor() != nil,
                  !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
            window.makeFirstResponder(nil)
            return event
        }
    }

    func removeClickMonitor() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }
}

struct MacIcon: View {
    let name: String
    let size: CGFloat

    init(_ name: String, size: CGFloat = 20) {
        self.name = name
        self.size = size
    }

    var body: some View {
        Image("regen-" + name).resizable().renderingMode(.template)
            .scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
    }
}

private struct ArtworkFill: View {
    let url: URL?

    var body: some View {
        GeometryReader { geometry in
            MusicImage(url: url) { image in
                image.resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
            } placeholder: {
                ZStack {
                    Studio.carbon
                    MacIcon("music", size: 28).foregroundStyle(Studio.fog)
                }
            }
        }
    }
}

private struct ArtworkChrome: ViewModifier {
    var radius = ArtworkRadius.detail
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        content
            .aspectRatio(1, contentMode: .fit)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(AppearanceColors.separator, lineWidth: 1 / displayScale)
            }
            .accessibilityHidden(true)
    }
}

private struct Artwork: View {
    let url: URL?
    var radius = ArtworkRadius.detail

    var body: some View { ArtworkFill(url: url).modifier(ArtworkChrome(radius: radius)) }
}

private struct PlaylistCover: View {
    let urls: [URL]

    var body: some View {
        if urls.count == 4 {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    ForEach(0..<2) { row in
                        HStack(spacing: 0) {
                            ForEach(0..<2) { column in
                                ArtworkFill(url: urls[row * 2 + column])
                                    .frame(width: geometry.size.width / 2, height: geometry.size.height / 2)
                            }
                        }
                    }
                }
            }.modifier(ArtworkChrome(radius: ArtworkRadius.grid))
        } else {
            Artwork(url: urls.first, radius: ArtworkRadius.grid)
        }
    }
}

private struct PlaylistRow: Identifiable {
    let item: PlaylistItem
    let number: Int
    let track: Track?
    let queueIndex: Int?
    var id: String { item.id }
}

@main
struct SyncstrApp: App {
    @StateObject private var library: Library
    @StateObject private var playback: PhonePlayback

    init() {
        LegacyKeychainCleanup.schedule()
        let library = Library()
        _library = StateObject(wrappedValue: library)
        _playback = StateObject(wrappedValue: PhonePlayback(library: library))
    }
    var body: some Scene {
        WindowGroup(Text(verbatim: "Syncstr"), for: UUID.self) { $id in
            LibraryWindow(library: library, id: $id).onAppear { _ = playback }
                .handlesExternalEvents(preferring: ["syncstr://"], allowing: ["syncstr://"])
                .modifier(AppAppearance())
        }
            .handlesExternalEvents(matching: ["syncstr://"])
            .restorationBehavior(.disabled)
            .defaultLaunchBehavior(.presented)
            .defaultSize(width: 1080, height: 740)
            .windowStyle(.hiddenTitleBar)
            .windowToolbarStyle(.unifiedCompact)
            .commands { PlaybackCommands() }
        Settings { SettingsView(library: library).modifier(AppAppearance()) }
    }
}
