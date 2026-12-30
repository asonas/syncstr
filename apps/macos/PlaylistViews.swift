import SwiftUI

extension Library {
    func playlistCovers(_ document: PlaylistDocument) -> [URL] {
        var seen = Set<String>()
        var ids: [String] = []
        for item in document.items {
            guard let id = playlistTrack(item)?.coverArt, seen.insert(id).inserted else { continue }
            ids.append(id)
            if ids.count == 4 { break }
        }
        return ids.prefix(ids.count == 4 ? 4 : 1).compactMap { artworkURL(for: $0) }
    }
}

#if os(iOS)
struct PlaylistBrowser: View {
    @ObservedObject var library: Library
    var parent: String? = nil

    private var title: String { parent == nil ? String(localized: "All Playlists") : library.playlists.first { $0.id == parent }?.name ?? String(localized: "Folder") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let message = library.playlistMessage {
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 32).padding(.bottom, 16)
            }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppearanceColors.content)
        .navigationTitle(title)
        .toolbar { ToolbarItemGroup(placement: .primaryAction) { actions } }
        .task { await library.refreshPlaylists() }
    }

    private var actions: some View {
        Button("Refresh", action: library.transfer.refreshConnection)
            .disabled(library.transfer.hostConnection == nil)
    }

    private var content: some View {
        let children = library.playlistOutline.children(of: parent)
        let playlistsStart = children.firstIndex { $0.kind != "folder" } ?? children.endIndex
        return List {
            if children.isEmpty {
                (library.refreshingPlaylists ? Text("Syncing playlists…") : Text("No playlists"))
                    .foregroundStyle(.secondary)
            }
            section("Folders", documents: children[..<playlistsStart])
            section("Playlists", documents: children[playlistsStart...])
        }
        .scrollContentBackground(.hidden)
        .background(AppearanceColors.content)
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, documents: ArraySlice<PlaylistDocument>) -> some View {
        if !documents.isEmpty {
            Section(title) {
                ForEach(documents) { document in
                    NavigationLink(value: PhoneRoute.playlist(document.id)) {
                        HStack(spacing: 16) {
                            PlaylistArtwork(library: library, document: document).frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(document.name)
                                if document.kind != "folder" { Text("\(document.items.count) tracks").font(.caption).foregroundStyle(.secondary) }
                                if library.playlistConflicts.contains(document.id) { Text("Has a conflict").font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }
}

private struct PlaylistArtwork: View {
    @ObservedObject var library: Library
    let document: PlaylistDocument
    var body: some View {
        GeometryReader { geometry in
            let urls = library.playlistCovers(document)
            if urls.count >= 4 {
                VStack(spacing: 0) {
                    ForEach(0..<2) { row in
                        HStack(spacing: 0) { ForEach(0..<2) { column in image(urls[row * 2 + column]).frame(width: geometry.size.width / 2, height: geometry.size.height / 2).clipped() } }
                    }
                }
            } else { image(urls.first) }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
    }
    private func image(_ url: URL?) -> some View {
        MusicImage(url: url) { $0.resizable().scaledToFill() } placeholder: {
            AppearanceColors.control.overlay { Image("regen-music").renderingMode(.template).resizable().scaledToFit().padding(12).foregroundStyle(.secondary) }
        }
    }
}

struct PlaylistDetail: View {
    @ObservedObject var library: Library
    let document: PlaylistDocument
    @State private var search = ""
    private var playable: [(item: PlaylistItem, track: Track)] { document.items.compactMap { item in library.playlistTrack(item).map { (item, $0) } } }
    var body: some View {
        List {
            Section {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 20) {
                        PlaylistArtwork(library: library, document: document).frame(width: 160, height: 160)
                        heading.frame(minWidth: 280, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 20) {
                        PlaylistArtwork(library: library, document: document).frame(width: 160, height: 160).frame(maxWidth: .infinity)
                        heading
                    }
                }.padding(.vertical, 16)
                if library.playlistConflicts.contains(document.id) { Text("This playlist has conflicting imports. It can't be played until the conflict is resolved.") }
            }
            ForEach(document.items.filter { search.isEmpty || $0.title.localizedStandardContains(search) || ($0.artist?.localizedStandardContains(search) ?? false) }) { item in
                Button {
                    if let index = playable.firstIndex(where: { $0.item.id == item.id }) { library.playPlaylist(playable.map(\.track), at: index) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                            if let artist = item.artist { Text(artist).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if library.playlistTrack(item) == nil { Text("Unresolved").font(.caption).foregroundStyle(.secondary) }
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(library.playlistTrack(item) == nil || library.playlistConflicts.contains(document.id))
            }
        }
        .searchable(text: $search, prompt: "Search Playlists")
        .scrollContentBackground(.hidden)
        .background(AppearanceColors.content)
        .navigationTitle(document.name)
    }

    private var heading: some View {
        let unavailable = playable.isEmpty || library.playlistConflicts.contains(document.id)
        return VStack(alignment: .leading, spacing: 16) {
            Text(document.name).font(.title2.bold())
            Text("\(document.items.count) tracks · \(playable.count) playable").font(.caption).foregroundStyle(.secondary)
            if document.kind == "snapshot" { Text("A snapshot of the tracks at import time. Automatic updates from rules aren't supported.").font(.caption).foregroundStyle(.secondary) }
            HStack(spacing: 16) {
                Button { library.startAlbum(playable.map(\.track), shuffled: true) } label: {
                    Image(systemName: "shuffle").frame(width: 44, height: 44)
                }.buttonStyle(.plain).accessibilityLabel("Shuffle Play")
                Button { library.startAlbum(playable.map(\.track)) } label: {
                    // A label in a list reserves a wide icon column at large text sizes.
                    HStack(spacing: 8) {
                        Image("regen-filled-play").renderingMode(.template).accessibilityHidden(true)
                        Text("Play").lineLimit(1).minimumScaleFactor(0.5)
                    }
                        .foregroundStyle(unavailable ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
                        .frame(maxWidth: .infinity, minHeight: 32)
                }.buttonStyle(.borderedProminent).tint(AppearanceColors.action)
                if library.showsOfflineSaveControls {
                    OfflineSaveControls(library: library, tracks: playable.map(\.track), scope: "playlist:" + document.id, iconOnly: true).frame(width: 44)
                }
            }
            .disabled(unavailable)
        }
    }

}
#endif
