#if DEBUG && os(macOS)
import Foundation

/// Send just the filters chosen by the listener. Match titles against the local
/// catalog (including hidden albums) only after receiving a page of results.
struct BandcampReleaseQuery: Equatable {
    enum Period: CaseIterable {
        case any, month, year

        var title: String {
            switch self {
            case .any: String(localized: "Any", comment: "Release date filter: no restriction.")
            case .month: String(localized: "Past 30 Days", comment: "Release date filter.")
            case .year: String(localized: "Past Year", comment: "Release date filter.")
            }
        }
    }

    var artist = ""
    var label = ""
    var tag = ""
    var period: Period = .any

    var hasFilter: Bool {
        period != .any || [artist, label, tag].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var fallback: URL {
        let text = [artist, label, tag].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return text.isEmpty ? BandcampPage.discover : BandcampPage.search(text)
    }

    func request(offset: Int, today: Date, timeZone: TimeZone = .current) -> URL? {
        guard hasFilter else { return nil }
        var search = ["status:official"]
        for (field, text) in [("artistname", artist), ("label", label), ("tag", tag)] {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { search.append("\(field):\"\(MusicBrainzArtworkSearch.query(value))\"") }
        }
        if period != .any {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let interval = period == .month ? DateComponents(day: -29) : DateComponents(year: -1)
            guard let start = calendar.date(byAdding: interval, to: today) else { return nil }
            let format = Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
            search.append("date:[\(format.format(start)) TO \(format.format(today))]")
        }
        var url = URLComponents(string: "https://musicbrainz.org/ws/2/release/")!
        url.queryItems = [
            URLQueryItem(name: "query", value: search.joined(separator: " AND ")),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "50"),
            URLQueryItem(name: "offset", value: String(offset))
        ]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return url.url
    }
}

struct BandcampReleaseResults {
    typealias Release = MusicBrainzArtworkSearch.Release
    private(set) var releases: [Release] = []
    private(set) var offset = 0
    private(set) var hasMore = false

    private struct Identity: Hashable {
        let artist: String
        let title: String

        init(_ artist: String, _ title: String) {
            func normalize(_ value: String) -> String {
                value.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                    .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }
            self.artist = normalize(artist)
            self.title = normalize(title)
        }
    }

    @concurrent
    func addingPage(_ data: Data, visible: [Album], hidden: [Album]) async throws -> Self {
        let page = try JSONDecoder().decode(MusicBrainzArtworkSearch.Document.self, from: data)
        var updated = self
        updated.append(page, excluding: visible + hidden)
        return updated
    }

    mutating func append(_ page: MusicBrainzArtworkSearch.Document, excluding library: [Album]) {
        let owned = Set(library.map { Identity($0.artist, $0.title) })
        var seen = Set<String>()
        let candidates = (releases + page.releases).filter {
            UUID(uuidString: $0.id) != nil && !$0.artist.isEmpty && !$0.title.isEmpty && seen.insert($0.id).inserted
        }.sorted { ($0.date ?? "") > ($1.date ?? "") }
        var titles = owned
        releases = candidates.filter { titles.insert(Identity($0.artist, $0.title)).inserted }
        offset += page.releases.count
        hasMore = !page.releases.isEmpty && offset < (page.count ?? 0)
    }
}

/// Only follow links explicitly listed as download stores. The listener chooses
/// whether to open a canonical Bandcamp page here or another store externally.
struct BandcampStore: Identifiable, Equatable {
    let name: String
    let url: URL
    var id: URL { url }

    static func request(_ release: String) -> URL? {
        guard UUID(uuidString: release) != nil else { return nil }
        return URL(string: "https://musicbrainz.org/ws/2/release/\(release)?inc=url-rels&fmt=json")
    }

    static func stores(in data: Data, for id: String) throws -> [Self] {
        struct Document: Decodable {
            struct Relation: Decodable {
                struct Link: Decodable { let resource: String }
                let type: String
                let url: Link?
            }
            let id: String
            let relations: [Relation]
        }
        let document = try JSONDecoder().decode(Document.self, from: data)
        guard document.id == id else { throw CoverArtError.unavailable }
        var urls = Set<URL>()
        return document.relations.compactMap { relation -> Self? in
            guard relation.type == "purchase for download", let resource = relation.url?.resource,
                  let url = URL(string: resource), BandcampPage.isHTTPS(url) else { return nil }
            let store: Self
            if let canonical = BandcampPage.release(url) {
                store = Self(name: "Bandcamp", url: canonical)
            } else {
                switch url.host?.lowercased() {
                case "ototoy.jp" where url.path.hasPrefix("/_/default/p/"):
                    store = Self(name: "OTOTOY", url: url)
                case "mora.jp" where url.path.hasPrefix("/package/"):
                    store = Self(name: "mora", url: url)
                case "itunes.apple.com", "music.apple.com":
                    guard url.pathComponents.contains("album") else { return nil }
                    store = Self(name: "iTunes Store", url: url)
                default: return nil
                }
            }
            return urls.insert(store.url).inserted ? store : nil
        }.sorted { $0.name < $1.name }
    }
}
#endif
