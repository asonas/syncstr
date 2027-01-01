import SwiftUI

struct PhoneAlbumBrowser: View {
    @ObservedObject var library: Library
    @Binding var path: [PhoneRoute]
    @Binding var openedID: String?
    var hidden = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var query = ""
    @State private var searching = false
    @State private var returnQuery: String?
    @State private var scrollPosition = ScrollPosition(idType: String.self)
    @State private var hasSize = false
    @FocusState private var searchFocused: Bool

    private var albums: [Album] {
        library.sortedAlbums(
            (hidden ? library.hiddenAlbums : library.albums).filter {
                query.isEmpty || $0.title.localizedStandardContains(query) || $0.artist.localizedStandardContains(query)
            })
    }

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 160), spacing: 20)],
                spacing: 32
            ) {
                ForEach(albums) { album in
                    albumCard(album).id(album.id)
                }
            }
            .scrollTargetLayout()
            .padding(20)
        }
        .overlay {
            if albums.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? (hidden ? String(localized: "No Hidden Albums") : String(localized: "No Albums")) : String(localized: "No Matching Albums"),
                    systemImage: "square.stack")
            }
        }
        .scrollPosition($scrollPosition)
        .scrollDismissesKeyboard(.interactively)
        .simultaneousGesture(TapGesture().onEnded { searchFocused = false })
        .background(PhoneStyle.graphite)
        .navigationTitle(hidden ? TabletSection.hidden.title : TabletSection.albums.title)
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $query, isPresented: $searching, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search Albums")
        .searchFocused($searchFocused)
        .toolbar { browserToolbar }
        .onAppear {
            // A restored stack can mount this list behind a detail. Keep the
            // scroll target until Back actually reveals the list.
            guard path.isEmpty || path.last == .category(hidden ? .hidden : .albums) else { return }
            if let returnQuery { query = returnQuery }
            returnQuery = nil
            centerOpenedAlbum()
        }
        .onScrollGeometryChange(for: Bool.self) { $0.containerSize.height > 0 } action: { _, sized in
            hasSize = sized
            centerOpenedAlbum()
        }
        .onKeyPress(.escape) {
            searchFocused = false
            return .handled
        }
    }

    /// Settings and Search rebuild the iPad split view, whose grid appears before
    /// it has a size. Scrolling at that point leaves the grid shifted sideways.
    private func centerOpenedAlbum() {
        guard hasSize, path.isEmpty || path.last == .category(hidden ? .hidden : .albums), let openedID else { return }
        scrollPosition.scrollTo(id: openedID, anchor: .center)
        self.openedID = nil
    }

    private func albumCard(_ album: Album) -> some View {
        Button {
            searchFocused = false
            open(album)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                PhoneArtwork(url: album.coverArt.flatMap { library.artworkURL(for: $0) }, radius: ArtworkRadius.grid)
                VStack(alignment: .leading, spacing: 4) {
                    Text(album.title).font(.callout.bold()).foregroundStyle(AppearanceColors.primary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    Text(album.artist).font(.subheadline).foregroundStyle(PhoneStyle.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(album.title), \(album.artist)")
        .accessibilityIdentifier("album-\(album.id)")
    }

    @ToolbarContentBuilder private var browserToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Picker("Sort By", selection: $library.albumSortField) {
                    Text("Title").tag(AlbumSortField.title)
                    Text("Artist").tag(AlbumSortField.artist)
                }
                Picker("Order", selection: $library.albumSortDescending) {
                    Text("Ascending").tag(false)
                    Text("Descending").tag(true)
                }
            } label: {
                Image("album-sort").resizable().renderingMode(.template).frame(width: 24, height: 24)
            }
            .accessibilityLabel("Sort By")
        }
    }

    private func open(_ album: Album) {
        // Ending native search clears its text; restore the filter on return.
        returnQuery = query
        searching = false
        path.append(.album(album.id))
    }
}
