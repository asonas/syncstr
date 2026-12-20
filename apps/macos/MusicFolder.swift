import AVFoundation
import Foundation

enum FolderSetup {
    case scanning(name: String, done: Int, total: Int)
    case empty(String)
    case failure(String)
}

/// The selected directory stays authorized for as long as the library can play from it.
final class MusicFolderAccess: Sendable {
    let url: URL
    private let scoped: Bool
    let artworkDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init(_ url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
        try? FileManager.default.removeItem(at: artworkDirectory)
    }

    static func resolve(_ bookmark: Data) throws -> URL {
        var stale = false
        // Every successful scan writes a fresh bookmark, including after a move.
        return try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                       relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    func bookmark() throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                             includingResourceValuesForKeys: nil, relativeTo: nil)
    }
}

struct MusicFolder: Sendable {
    let access: MusicFolderAccess
    let id: String
    let tracks: [Track]
    let albums: [Album]
    let files: [String: URL]
    let artwork: [String: URL]

    var name: String { access.url.lastPathComponent }

    private static func identifier(_ value: String) -> String {
        "folder-" + LocalMusicStore.digest(Data(value.utf8))
    }

    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "alac", "caf"]

    static func audioFiles(in root: URL) throws -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        var failure: Error?
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, error in
                    if url.standardizedFileURL == root.standardizedFileURL { failure = error }
                    return failure == nil
                }) else { throw CocoaError(.fileReadNoPermission) }
        var urls: [URL] = []
        while let file = entries.nextObject() as? URL {
            try Task.checkCancellation()
            guard audioExtensions.contains(file.pathExtension.lowercased()),
                  let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            urls.append(file)
        }
        if let failure { throw failure }
        return urls.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    @concurrent
    static func scan(_ access: MusicFolderAccess,
                     progress: @MainActor @Sendable (Int, Int) -> Void) async throws -> MusicFolder {
        let urls = try audioFiles(in: access.url)
        var tracks: [Track] = []
        var files: [String: URL] = [:]
        var artists: [String: String] = [:]
        var artwork: [String: URL] = [:]
#if DEBUG
        var records: [URL: BandcampRecord] = [:]
#endif
        for (index, url) in urls.enumerated() {
            try Task.checkCancellation()
            if index.isMultiple(of: max(1, urls.count / 100)) { await progress(index, urls.count) }
            let asset = AVURLAsset(url: url)
            guard (try? await asset.load(.isPlayable)) == true,
                  let audio = try? await asset.loadTracks(withMediaType: .audio), !audio.isEmpty else { continue }
            let tags = (try? await asset.load(.metadata)) ?? []
            let common = (try? await asset.load(.commonMetadata)) ?? []
            func text(_ item: AVMetadataItem?) async -> String? {
                guard let value = try? await item?.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !value.isEmpty else { return nil }
                return value
            }
            func number(_ itunes: AVMetadataIdentifier, _ id3: AVMetadataIdentifier) async -> Int? {
                if let item = tags.first(where: { $0.identifier == itunes }),
                   let data = try? await item.load(.dataValue), data.count >= 4 {
                    // iTunes trkn and disk start with two reserved bytes and a big-endian index.
                    return Int(data[2]) * 256 + Int(data[3])
                }
                let value = await text(tags.first { $0.identifier == id3 })
                return value?.split(separator: "/").first.flatMap { Int($0) }
            }
            let parent = url.deletingLastPathComponent()
            var title = await text(common.first { $0.commonKey == .commonKeyTitle })
            var album = await text(common.first { $0.commonKey == .commonKeyAlbumName })
            var albumArtist = await text(tags.first { $0.identifier == .iTunesMetadataAlbumArtist || $0.identifier == .id3MetadataBand })
            var artist = await text(common.first { $0.commonKey == .commonKeyArtist })
            var track = await number(.iTunesMetadataTrackNumber, .id3MetadataTrackNumber)
            var disc = await number(.iTunesMetadataDiscNumber, .id3MetadataPartOfASet)
#if DEBUG
            if parent.lastPathComponent.hasSuffix(" [Bandcamp]") {
                if records[parent] == nil { records[parent] = BandcampRecord.load(in: parent) }
                if let record = records[parent], let song = record.files[url.lastPathComponent] {
                    title = title ?? song.title
                    album = album ?? record.album
                    artist = artist ?? song.artist
                    albumArtist = albumArtist ?? record.artist
                    track = track ?? song.track
                    disc = disc ?? song.disc
                }
            }
#endif
            let credit = artist ?? albumArtist ?? String(localized: "Unknown Artist", comment: "Artist name when the track has none.")
            let group = identifier((albumArtist ?? credit) + "\0" + (album ?? parent.path))
            if let albumArtist { artists[group] = albumArtist }
            if artwork[group] == nil {
                let embedded = try? await common.first { $0.commonKey == .commonKeyArtwork }?.load(.dataValue)
                artwork[group] = cover(embedded, parent: parent, directory: access.artworkDirectory, group: group)
            }
            let seconds = try? await asset.load(.duration).seconds
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let id = identifier(url.path)
            files[id] = url
            tracks.append(Track(id: id, title: title ?? url.deletingPathExtension().lastPathComponent,
                                artist: credit, album: album ?? parent.lastPathComponent, albumId: group,
                                duration: seconds.flatMap { $0.isFinite ? $0 : nil },
                                track: track, discNumber: disc,
                                suffix: url.pathExtension.lowercased(),
                                addedAt: modified.map { Int64($0.timeIntervalSince1970 * 1000) }))
        }
        try Task.checkCancellation()
        await progress(urls.count, urls.count)
        for index in tracks.indices where artwork[tracks[index].albumKey] != nil {
            tracks[index].coverArt = tracks[index].albumKey
        }
        let albums = Library.preparedAlbums(tracks, organization: nil, albumArtists: artists)
        return MusicFolder(access: access, id: identifier(access.url.standardizedFileURL.path),
                           tracks: tracks, albums: albums, files: files, artwork: artwork)
    }

    private static func cover(_ data: Data?, parent: URL, directory: URL, group: String) -> URL? {
        if let data, let thumbnail = ArtworkImage.normalize(data) {
            let url = directory.appendingPathComponent(group).appendingPathExtension("jpg")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try thumbnail.write(to: url)
                return url
            } catch { /* Try a cover stored alongside the tracks. */ }
        }
        for name in ["cover.jpg", "folder.jpg", "cover.png", "folder.png"] {
            let url = parent.appendingPathComponent(name)
            if let properties = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
               properties.isRegularFile == true, properties.isSymbolicLink != true { return url }
        }
        return nil
    }
}
