#if DEBUG
import Foundation

/// Searches MusicBrainz releases and fetches their Cover Art Archive front images.
/// The listener picks a release: title matches include cover albums and pseudo-releases, so nothing is applied automatically.
struct MusicBrainzArtworkSearch: ArtworkSearchPlugin {
    let name = "MusicBrainz"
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

    func search(_ text: String) async throws -> [ArtworkSearchResult] {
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

    struct Document: Decodable {
        let releases: [Release]
    }

    struct Release: Decodable, Identifiable {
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

        var artist: String { (artistCredit ?? []).map { $0.name + ($0.joinphrase ?? "") }.joined() }
        var labels: [String] {
            (labelInfo ?? []).map { info in
                [info.label?.name, info.catalogNumber].compactMap { $0 }.joined(separator: " ")
            }.filter { !$0.isEmpty }
        }
    }

    static func releases(_ data: Data) throws -> [ArtworkSearchResult] {
        guard let document = try? JSONDecoder().decode(Document.self, from: data) else { throw CoverArtError.unavailable }
        return document.releases.map { release in
            let labels = release.labels
            let details = [release.status, release.date, release.country,
                           labels.isEmpty ? nil : labels.joined(separator: "、"),
                           release.trackCount.map { "\($0)曲" }].compactMap { $0 }.filter { !$0.isEmpty }
            let title = release.disambiguation.flatMap { $0.isEmpty ? nil : "\(release.title)（\($0)）" } ?? release.title
            return ArtworkSearchResult(id: release.id, title: title, artist: release.artist,
                                       details: details.joined(separator: " · "), thumbnail: front(release.id, size: 250))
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

enum CoverArtError: LocalizedError {
    case unavailable, noFront
    var errorDescription: String? {
        switch self {
        case .unavailable: "MusicBrainzから取得できませんでした。しばらくしてから再試行してください。"
        case .noFront: "このリリースには表ジャケットの画像がありません。"
        }
    }
}
#endif
