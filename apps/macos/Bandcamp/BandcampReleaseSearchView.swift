#if DEBUG && os(macOS)
import SwiftUI

@MainActor
final class BandcampReleaseSearch: ObservableObject {
    @Published var query: BandcampReleaseQuery {
        didSet { if query != oldValue { error = nil } }
    }
    @Published private(set) var results = BandcampReleaseResults()
    @Published private(set) var submitted: BandcampReleaseQuery?
    @Published private(set) var stores: [String: [BandcampStore]] = [:]
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    private let provider = MusicBrainzArtworkSearch()
    private var task: Task<Void, Never>?
    private var today = Date()

    init(artist: String) {
        query = BandcampReleaseQuery(artist: artist, period: artist.isEmpty ? .year : .any)
    }

    func cancel() { task?.cancel() }

    private func load(_ url: URL, apply: @escaping (Data) async throws -> Void) {
        guard task == nil else { return }
        error = nil
        loading = true
        task = Task {
            defer { loading = false; task = nil }
            do {
                let data = try await provider.releaseData(url)
                try Task.checkCancellation()
                try await apply(data)
            } catch {
                if !Task.isCancelled { self.error = CoverArtError.unavailable.localizedDescription }
            }
        }
    }

    func search(_ library: Library, more: Bool = false) {
        guard !loading else { return }
        if !more { today = Date() }
        let filter = query
        guard let url = filter.request(offset: more ? results.offset : 0, today: today) else { return }
        if !more {
            results = BandcampReleaseResults()
            stores.removeAll()
            submitted = nil
        }
        load(url) { [self] data in
            let updated = try await results.addingPage(data, visible: library.albums, hidden: library.hiddenAlbums)
            try Task.checkCancellation()
            results = updated
            submitted = filter
        }
    }

    func findStores(for release: String) {
        guard let url = BandcampStore.request(release) else { return }
        load(url) { [self] data in stores[release] = try BandcampStore.stores(in: data, for: release) }
    }
}

struct BandcampReleaseSearchView: View {
    @ObservedObject var search: BandcampReleaseSearch
    let library: Library
    let open: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Find Releases Not in Your Library").font(.title2.bold())
            Text("Your search filters are sent to MusicBrainz. Artist and release names are matched on this device to exclude releases you already own.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            filters
                .disabled(search.loading)
                .onSubmit { search.search(library) }
            if search.loading {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Asking MusicBrainz…")
                    Button("Cancel") { search.cancel() }
                }
            } else if let error = search.error {
                Text(error).foregroundStyle(.secondary)
                Button(search.query.fallback == BandcampPage.discover ? String(localized: "Open Discover") : String(localized: "Search Directly on Bandcamp")) {
                    open(search.query.fallback)
                }
            }
            Divider()
            results
        }
        .padding(20)
        .onDisappear { search.cancel() }
    }

    private var filters: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("Artist", text: $search.query.artist)
                if !library.artistNames.isEmpty {
                    Menu("Choose from Library") {
                        let artists = library.artistNames.lazy.filter {
                            search.query.artist.isEmpty || $0.localizedStandardContains(search.query.artist)
                        }.prefix(20)
                        ForEach(Array(artists), id: \.self) { artist in
                            Button(artist) { search.query.artist = artist }
                        }
                        if artists.isEmpty { Text("No matching artists") }
                    }
                    .fixedSize()
                    .help("Shows the first 20 artists matching the Artist field")
                }
                Picker("Release Date", selection: $search.query.period) {
                    ForEach(BandcampReleaseQuery.Period.allCases, id: \.self) { Text($0.title).tag($0) }
                }.fixedSize()
            }
            HStack {
                TextField("Label", text: $search.query.label)
                TextField("Tag", text: $search.query.tag)
                Button("Search") { search.search(library) }
                    .disabled(!search.query.hasFilter)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder private var results: some View {
        if search.submitted != search.query {
            Spacer()
            if !search.loading && search.error == nil {
                Text("Specify at least one of artist, release date, label, or tag.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
            Spacer()
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if search.results.releases.isEmpty {
                        Text("No new candidates in the results retrieved.").foregroundStyle(.secondary)
                        Button(search.query.fallback == BandcampPage.discover ? String(localized: "Open Discover") : String(localized: "Search Directly on Bandcamp")) {
                            open(search.query.fallback)
                        }
                    }
                    ForEach(search.results.releases) { release in
                        releaseRow(release)
                        Divider()
                    }
                    if search.results.hasMore {
                        Button("Load More") { search.search(library, more: true) }.disabled(search.loading)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func releaseRow(_ release: MusicBrainzArtworkSearch.Release) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(release.title).font(.headline)
                    Text(([release.artist, release.date].compactMap { $0 } + release.labels).joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if search.stores[release.id] == nil {
                    Button("Check Stores") { search.findStores(for: release.id) }.disabled(search.loading)
                }
                Button("Search on Bandcamp") { open(BandcampPage.search("\(release.artist) \(release.title)")) }
            }
            if let stores = search.stores[release.id] {
                if stores.isEmpty {
                    Text("No supported stores are listed.").font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(stores) { store in
                        if BandcampPage.release(store.url) != nil {
                            Button("Open Release on Bandcamp") { open(store.url) }.buttonStyle(.link)
                        } else {
                            Link(destination: store.url) { Text(verbatim: "\(store.name) · \(store.url.lastPathComponent)") }
                                .help("Open in Browser")
                        }
                    }
                }
            }
        }
        .textSelection(.enabled)
    }
}
#endif
