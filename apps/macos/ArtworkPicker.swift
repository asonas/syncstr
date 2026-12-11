import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// One MusicBrainz release whose front cover the Cover Art Archive may hold.
struct CoverArtRelease: Identifiable, Equatable {
    let id: String
    let title: String
    let artist: String
    let details: String
    var thumbnail: URL { CoverArtArchive.front(id, size: 250) }
}

/// Searches MusicBrainz releases and fetches their Cover Art Archive front images.
/// The listener picks a release: title matches include cover albums and pseudo-releases, so nothing is applied automatically.
struct CoverArtArchive {
    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        let settings = configuration.copy() as! URLSessionConfiguration
        settings.urlCache = nil
        settings.httpCookieStorage = nil
        settings.urlCredentialStorage = nil
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        // MusicBrainz asks for an application name and a contact URL; this names the project, not the listener.
        settings.httpAdditionalHeaders = ["User-Agent": "Syncstr/\(version) ( https://github.com/asonas/syncstr )"]
        session = URLSession(configuration: settings)
    }

    static func front(_ release: String, size: Int) -> URL {
        URL(string: "https://coverartarchive.org/release/\(release)/front-\(size)")!
    }

    /// Escapes Lucene operators, so a title such as "-Splatune-" is not read as an exclusion.
    static func query(_ text: String) -> String {
        let special = Set("+-&|!(){}[]^\"~*?:\\/")
        return String(text.flatMap { special.contains($0) ? ["\\", $0] : [$0] })
    }

    func search(_ text: String) async throws -> [CoverArtRelease] {
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release/")!
        components.queryItems = [
            URLQueryItem(name: "query", value: Self.query(text)),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "25"),
        ]
        let (data, reply) = try await session.data(from: components.url!)
        guard (reply as? HTTPURLResponse)?.statusCode == 200 else { throw CoverArtError.unavailable }
        return try Self.releases(data)
    }

    static func releases(_ data: Data) throws -> [CoverArtRelease] {
        struct Document: Decodable { let releases: [Release] }
        struct Release: Decodable {
            struct Credit: Decodable { let name: String; let joinphrase: String? }
            struct LabelInfo: Decodable {
                struct Label: Decodable { let name: String }
                let label: Label?
                let catalogNumber: String?
                enum CodingKeys: String, CodingKey { case label, catalogNumber = "catalog-number" }
            }
            let id: String
            let title: String
            let status: String?
            let date: String?
            let country: String?
            let disambiguation: String?
            let trackCount: Int?
            let artistCredit: [Credit]?
            let labelInfo: [LabelInfo]?
            enum CodingKeys: String, CodingKey {
                case id, title, status, date, country, disambiguation
                case trackCount = "track-count", artistCredit = "artist-credit", labelInfo = "label-info"
            }
        }
        guard let document = try? JSONDecoder().decode(Document.self, from: data) else { throw CoverArtError.unavailable }
        return document.releases.map { release in
            let artist = (release.artistCredit ?? []).map { $0.name + ($0.joinphrase ?? "") }.joined()
            let labels = (release.labelInfo ?? []).map { info in
                [info.label?.name, info.catalogNumber].compactMap { $0 }.joined(separator: " ")
            }.filter { !$0.isEmpty }
            let details = [release.status, release.date, release.country,
                           labels.isEmpty ? nil : labels.joined(separator: "、"),
                           release.trackCount.map { "\($0)曲" }].compactMap { $0 }.filter { !$0.isEmpty }
            let title = release.disambiguation.flatMap { $0.isEmpty ? nil : "\(release.title)（\($0)）" } ?? release.title
            return CoverArtRelease(id: release.id, title: title, artist: artist, details: details.joined(separator: " · "))
        }
    }

    func frontImage(_ release: String) async throws -> Data {
        let (data, reply) = try await session.data(from: Self.front(release, size: 500))
        switch (reply as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 404: throw CoverArtError.noFront
        default: throw CoverArtError.unavailable
        }
    }
}

enum ArtworkChangeFailure {
    /// A host from before the write route answers 404 for the whole path, the same as for an unknown album.
    static func message(_ error: Error) -> String {
        if case HostAPIError.notFound = error {
            return "このホストがアートワークの変更に対応していないか、アルバムが見つかりません。"
        }
        return error.localizedDescription
    }
}

enum CoverArtError: LocalizedError {
    case unavailable, noFront
    var errorDescription: String? {
        switch self {
        case .unavailable: "MusicBrainzから取得できませんでした。しばらくしてから再試行してください。"
        case .noFront: "このリリースには表ジャケットの画像がありません。"
        }
    }
}

struct ArtworkPickerSheet: View {
    @ObservedObject var library: Library
    let album: Album
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var results: [CoverArtRelease] = []
    @State private var selection: CoverArtRelease.ID?
    @State private var searched = false
    @State private var working = false
    @State private var failure: String?
    private let archive = CoverArtArchive()

    init(library: Library, album: Album) {
        self.library = library
        self.album = album
        _query = State(initialValue: album.title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("「\(album.title)」のアートワーク").font(.headline)
            HStack {
                TextField("MusicBrainzのリリースを検索", text: $query).onSubmit(search)
                    // Return while editing searches; it must not apply a release picked before the edit.
                    .onChange(of: query) { selection = nil }
                Button("検索", action: search).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
            List(results, selection: $selection) { release in
                HStack(spacing: 12) {
                    AsyncImage(url: release.thumbnail) { image in
                        image.resizable().scaledToFill()
                    } placeholder: { Color.secondary.opacity(0.15) }
                        .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(release.title).lineLimit(2)
                        Text(release.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        Text(release.details).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
            }
            .overlay {
                if searched && results.isEmpty && !working {
                    Text("一致するリリースがありません。").foregroundStyle(.secondary)
                }
            }
            if let failure {
                Text(failure).font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("ファイルを選択…", action: chooseFile)
                if library.hasChosenArtwork(album.id) {
                    Button("自動選択に戻す") { apply { nil } }
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("このアートワークを使う") {
                    guard let release = selection else { return }
                    apply { try await archive.frontImage(release) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil)
            }
            .disabled(working)
        }
        .padding(20)
        .frame(width: 560, height: 520)
        .task { search() }
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        working = true
        failure = nil
        Task {
            defer { working = false }
            do {
                results = try await archive.search(text)
                selection = nil
                searched = true
            } catch { failure = error.localizedDescription }
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        apply { try Data(contentsOf: url) }
    }

    private func apply(_ image: @escaping () async throws -> Data?) {
        working = true
        failure = nil
        Task {
            defer { working = false }
            do {
                try await library.transfer.chooseAlbumArtwork(album.id, image: try await image())
                dismiss()
            } catch { failure = ArtworkChangeFailure.message(error) }
        }
    }
}
