#if DEBUG && os(macOS)
import CryptoKit
import Foundation
import Security

struct BandcampCredentials: Codable, Sendable {
    let username: String
    let password: String
}

protocol BandcampLoginStore: Sendable {
    func load() async throws -> BandcampCredentials?
    func save(_ credentials: BandcampCredentials) async throws
    func remove() async throws
}

actor BandcampKeychain: BandcampLoginStore {
    static let shared = BandcampKeychain()

    private var key: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword,
         kSecAttrService: (Bundle.main.bundleIdentifier ?? "Syncstr") + ".bandcamp.subsonic",
         kSecAttrAccount: "collection",
         kSecAttrSynchronizable: false]
    }

    func load() throws -> BandcampCredentials? {
        var query = key
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let credentials = try? JSONDecoder().decode(BandcampCredentials.self, from: data)
        else { throw BandcampError.keychain }
        return credentials
    }

    func save(_ credentials: BandcampCredentials) throws {
        try Task.checkCancellation()
        let attributes: [CFString: Any] = [
            kSecValueData: try JSONEncoder().encode(credentials),
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(key.merging(attributes) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw BandcampError.keychain }
    }

    func remove() throws {
        try Task.checkCancellation()
        let status = SecItemDelete(key as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw BandcampError.keychain }
    }
}

enum BandcampError: LocalizedError, Equatable {
    case authentication, keychain, unavailable, invalidResponse, incompleteAlbum, invalidAudio, incompatibleFormat
    case cannotWrite, emptySelection, duplicate, invalidArchive, savedOnly, wrongRelease

    var errorDescription: String? {
        switch self {
        case .authentication: "接続できません。Fan Settingsで発行したSubsonic専用のユーザー名とパスワードを確認してください。"
        case .keychain: "キーチェーンを使えません。アクセスを許可してから再試行してください。"
        case .unavailable: "Bandcampに接続できません。通信環境を確認してから再試行してください。"
        case .invalidResponse: "Bandcampから作品の情報を取得できませんでした。もう一度更新してください。"
        case .incompleteAlbum: "すべての曲を取得できませんでした。作品を更新してからもう一度お試しください。"
        case .invalidAudio: "音源が壊れているか、再生できない形式です。購入ページから別の形式をダウンロードしてください。"
        case .incompatibleFormat: "この形式には対応していません。FLAC、ALAC、MP3などを選んでください。"
        case .cannotWrite: "音楽フォルダに保存できません。空き容量と書き込み権限を確認してください。"
        case .emptySelection: "取り込める音源がありません。アルバムのZIP、フォルダ、音源ファイルを選んでください。"
        case .duplicate: "同じ音源か同じ名前のフォルダがあります。元のファイルは変更していません。"
        case .invalidArchive: "ZIPを展開できません。購入ページから再取得するか、展開済みのフォルダを選んでください。"
        case .savedOnly: "音源は保存しました。ライブラリを更新して、すべての曲が表示されるか確認してください。"
        case .wrongRelease: "曲数、作品名、曲名が購入済みの作品と一致しません。関連付けずに取り込む場合は、上の「ZIP・フォルダから取り込む」を使ってください。"
        }
    }
}

struct BandcampAlbum: Decodable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let artist: String?
    let songCount: Int?
    var song: [Song]?

    struct Song: Decodable, Equatable, Sendable {
        let id: String
        let title: String
        let artist: String?
        let track: Int?
        let discNumber: Int?
        let size: Int64?
        let suffix: String?
    }

    func checkedSongs(expected: BandcampAlbum) throws -> [Song] {
        guard id == expected.id, let song, !song.isEmpty,
              songCount.map({ $0 == song.count }) ?? true,
              expected.songCount.map({ $0 == song.count }) ?? true,
              song.allSatisfy({ !$0.id.isEmpty }), Set(song.map(\.id)).count == song.count
        else { throw BandcampError.incompleteAlbum }
        return song
    }
}

/// Credentials are never put in the web view or sent to a Syncstr host.
struct BandcampClient: Sendable {
    static let pageSize = 100
    private let credentials: BandcampCredentials
    private let session: URLSession

    init(_ credentials: BandcampCredentials, configuration: URLSessionConfiguration = .ephemeral) {
        self.credentials = credentials
        let settings = configuration.copy() as! URLSessionConfiguration
        settings.urlCache = nil
        settings.httpCookieStorage = nil
        settings.urlCredentialStorage = nil
        settings.timeoutIntervalForRequest = 60
        session = URLSession(configuration: settings)
    }

    enum Method: String { case getAlbumList2, getAlbum, download }

    func request(_ method: Method, id: String? = nil, offset: Int = 0) -> URLRequest {
        let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        // Token authentication as defined by Subsonic 1.13+. Never use its legacy p parameter.
        let token = Insecure.MD5.hash(data: Data((credentials.password + salt).utf8))
            .map { String(format: "%02x", $0) }.joined()
        var query = ["u": credentials.username, "s": salt, "t": token, "v": "1.16.1", "f": "json", "c": "Syncstr"]
        if method == .getAlbumList2 {
            query["type"] = "newest"
            query["size"] = String(Self.pageSize)
            query["offset"] = String(offset)
        }
        if let id { query["id"] = id }
        var endpoint = URLComponents(string: "https://bandcamp.com/api/subsonic/rest/\(method.rawValue).view")!
        endpoint.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        endpoint.percentEncodedQuery = endpoint.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return URLRequest(url: endpoint.url!, cachePolicy: .reloadIgnoringLocalCacheData)
    }

    private struct Envelope: Decodable {
        struct Response: Decodable {
            struct Failure: Decodable { let code: Int }
            struct List: Decodable { let album: [BandcampAlbum]? }
            let status: String
            let error: Failure?
            let albumList2: List?
            let album: BandcampAlbum?
        }
        let response: Response
        enum CodingKeys: String, CodingKey { case response = "subsonic-response" }
    }

    private func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw BandcampError.invalidResponse }
        if http.statusCode == 401 || http.statusCode == 403 { throw BandcampError.authentication }
        guard http.statusCode == 200 else { throw BandcampError.unavailable }
    }

    private func fetch(_ request: URLRequest) async throws -> Envelope.Response {
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await session.data(for: request, delegate: BandcampRedirects()) }
        catch { try Task.checkCancellation(); throw BandcampError.unavailable }
        try Task.checkCancellation()
        try check(response)
        guard data.count <= 8_388_608,
              let value = try? JSONDecoder().decode(Envelope.self, from: data).response
        else { throw BandcampError.invalidResponse }
        if let code = value.error?.code, [40, 41, 50].contains(code) { throw BandcampError.authentication }
        guard value.status == "ok", value.error == nil else { throw BandcampError.invalidResponse }
        return value
    }

    func albums(offset: Int = 0) async throws -> [BandcampAlbum] {
        let result = try await fetch(request(.getAlbumList2, offset: offset))
        guard let list = result.albumList2 else { throw BandcampError.invalidResponse }
        let albums = list.album ?? []
        guard albums.allSatisfy({ !$0.id.isEmpty }) else { throw BandcampError.invalidResponse }
        return albums
    }

    func songs(in album: BandcampAlbum) async throws -> [BandcampAlbum.Song] {
        let result = try await fetch(request(.getAlbum, id: album.id))
        guard let detail = result.album else { throw BandcampError.invalidResponse }
        return try detail.checkedSongs(expected: album)
    }

    func download(_ song: BandcampAlbum.Song, to file: URL) async throws {
        let (temp, response): (URL, URLResponse)
        do {
            (temp, response) = try await session.download(for: request(.download, id: song.id),
                                                          delegate: BandcampRedirects(allowAudio: true))
        } catch { try Task.checkCancellation(); throw BandcampError.unavailable }
        defer { try? FileManager.default.removeItem(at: temp) }
        try Task.checkCancellation()
        try check(response)
        let type = response.mimeType ?? ""
        guard type.hasPrefix("audio/") || type == "application/octet-stream" else { throw BandcampError.invalidAudio }
        let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, response.expectedContentLength < 0 || response.expectedContentLength == size,
              song.size.map({ $0 <= 0 || $0 == size }) ?? true else { throw BandcampError.incompleteAlbum }
        try FileManager.default.moveItem(at: temp, to: file)
    }
}

final class BandcampRedirects: NSObject, URLSessionTaskDelegate {
    let allowAudio: Bool
    init(allowAudio: Bool = false) { self.allowAudio = allowAudio }

    func redirectedRequest(_ url: URL) -> URLRequest? {
        guard allowAudio, BandcampPage.isHTTPS(url), let host = url.host?.lowercased(),
              host == "bcbits.com" || host.hasSuffix(".bcbits.com") || host == "bandcamp.com",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              !(components.queryItems ?? []).contains(where: { ["u", "s", "t", "p"].contains($0.name) })
        else { return nil }
        return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.flatMap(redirectedRequest))
    }
}
#endif
