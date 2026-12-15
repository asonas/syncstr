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
            Text("ライブラリにない作品を探す").font(.title2.bold())
            Text("検索条件をMusicBrainzに送ります。この端末でアーティスト名と作品名を照合し、所持済みの作品を除きます。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            filters
                .disabled(search.loading)
                .onSubmit { search.search(library) }
            if search.loading {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("MusicBrainzに問い合わせ中…")
                    Button("キャンセル") { search.cancel() }
                }
            } else if let error = search.error {
                Text(error).foregroundStyle(.secondary)
                Button(search.query.fallback == BandcampPage.discover ? "Discoverを開く" : "Bandcampで直接探す") {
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
                TextField("アーティスト", text: $search.query.artist)
                if !library.artistNames.isEmpty {
                    Menu("ライブラリから選ぶ") {
                        let artists = library.artistNames.lazy.filter {
                            search.query.artist.isEmpty || $0.localizedStandardContains(search.query.artist)
                        }.prefix(20)
                        ForEach(Array(artists), id: \.self) { artist in
                            Button(artist) { search.query.artist = artist }
                        }
                        if artists.isEmpty { Text("該当するアーティストがいません") }
                    }
                    .fixedSize()
                    .help("アーティスト欄の入力と一致する先頭20件を表示")
                }
                Picker("発売日", selection: $search.query.period) {
                    ForEach(BandcampReleaseQuery.Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.fixedSize()
            }
            HStack {
                TextField("レーベル", text: $search.query.label)
                TextField("タグ", text: $search.query.tag)
                Button("検索") { search.search(library) }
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
                Text("アーティスト、発売日、レーベル、タグのいずれかを指定してください。")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
            Spacer()
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if search.results.releases.isEmpty {
                        Text("取得した範囲に新しい候補はありません。").foregroundStyle(.secondary)
                        Button(search.query.fallback == BandcampPage.discover ? "Discoverを開く" : "Bandcampで直接探す") {
                            open(search.query.fallback)
                        }
                    }
                    ForEach(search.results.releases) { release in
                        releaseRow(release)
                        Divider()
                    }
                    if search.results.hasMore {
                        Button("さらに読み込む") { search.search(library, more: true) }.disabled(search.loading)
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
                    Button("販売先を確認") { search.findStores(for: release.id) }.disabled(search.loading)
                }
                Button("Bandcampで探す") { open(BandcampPage.search("\(release.artist) \(release.title)")) }
            }
            if let stores = search.stores[release.id] {
                if stores.isEmpty {
                    Text("対応する販売先の登録はありません。").font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(stores) { store in
                        if BandcampPage.release(store.url) != nil {
                            Button("Bandcampで作品を開く") { open(store.url) }.buttonStyle(.link)
                        } else {
                            Link("\(store.name) · \(store.url.lastPathComponent)", destination: store.url)
                                .help("ブラウザで開く")
                        }
                    }
                }
            }
        }
        .textSelection(.enabled)
    }
}
#endif
