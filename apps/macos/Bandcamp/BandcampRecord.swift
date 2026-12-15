#if DEBUG && os(macOS)
import Foundation

/// Stored alongside a complete album. File names are lookup keys only.
/// All file URLs used for verification come from the library scan.
struct BandcampRecord: Codable, Sendable {
    struct Song: Codable {
        let title: String
        let artist: String?
        let track: Int?
        let disc: Int?
        let sha256: String
    }

    let key: String
    let album: String
    let artist: String?
    var files: [String: Song] = [:]

    static func key(username: String, album: String) -> String {
        LocalMusicStore.digest(Data((username + "\0" + album).utf8))
    }

    private static let filename = ".syncstr-bandcamp.json"

    func save(in directory: URL) throws {
        let data = try JSONEncoder().encode(self)
        guard data.count <= 1_048_576 else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: directory.appendingPathComponent(Self.filename), options: .withoutOverwriting)
    }

    static func load(in directory: URL) -> Self? {
        let url = directory.appendingPathComponent(filename)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false, (values.fileSize ?? 0) <= 1_048_576,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    @concurrent
    static func verifiedAlbums(in folder: MusicFolder) async throws -> [String: Int] {
        let groups = Dictionary(grouping: folder.files.values.filter {
            $0.deletingLastPathComponent().lastPathComponent.hasSuffix(" [Bandcamp]")
        }, by: { $0.deletingLastPathComponent() })
        var result: [String: Int] = [:]
        for (directory, urls) in groups {
            try Task.checkCancellation()
            guard let record = load(in: directory), record.files.count == urls.count else { continue }
            var complete = true
            for url in urls {
                try Task.checkCancellation()
                guard let expected = record.files[url.lastPathComponent],
                      (try? LocalMusicStore.digest(file: url)) == expected.sha256 else { complete = false; break }
            }
            if complete { result[record.key] = urls.count }
        }
        try Task.checkCancellation()
        return result
    }
}
#endif
