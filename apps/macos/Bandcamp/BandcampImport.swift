#if DEBUG && os(macOS)
import AVFoundation
import AudioToolbox
import UniformTypeIdentifiers
import ZIPFoundation

enum BandcampImport {
    enum Source: Sendable {
        case local(URL)
        case purchased(BandcampAlbum, client: BandcampClient, key: String, files: URL? = nil)

        var selectedFiles: URL? {
            switch self {
            case .local(let url): url
            case .purchased(_, _, _, let files): files
            }
        }

        var directoryName: String {
            switch self {
            case .local(let url):
                return safeName(url.hasDirectoryPath ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent)
            case .purchased(let album, _, _, _):
                return safeName([album.artist, album.name].compactMap { $0 }.joined(separator: " - ")) + " [Bandcamp]"
            }
        }
    }

    struct Result: Sendable {
        let directory: URL
        let names: Set<String>
        let formats: [String]
        let audioDetails: [String]

        func isRegistered(in folder: MusicFolder) -> Bool {
            let paths = Set(folder.files.values.map { $0.standardizedFileURL.path })
            return !names.isEmpty && names.allSatisfy {
                paths.contains(directory.appendingPathComponent($0).standardizedFileURL.path)
            }
        }
    }

    typealias Progress = @MainActor @Sendable (String) -> Void

    /// Keep user files intact. The scanner skips the staging directory, and the final
    /// rename stays on the same volume even for a folder on an external disk.
    @concurrent
    static func run(_ source: Source, to root: URL, progress: Progress = { _ in }) async throws -> Result {
        let fm = FileManager.default
        let destination = root.appendingPathComponent(source.directoryName, isDirectory: true)
        let staging = root.appendingPathComponent(".syncstr-\(UUID().uuidString)", isDirectory: true)
        try Task.checkCancellation()
        guard !fm.fileExists(atPath: destination.path) else { throw BandcampError.duplicate }
        do { try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        catch { throw BandcampError.cannotWrite }
        defer { try? fm.removeItem(at: staging) }
        var record: BandcampRecord?
        var unmatched: [BandcampAlbum.Song] = []
        switch source {
        case .local(let url):
            await progress(String(localized: "Reading files…"))
            try Task.checkCancellation()
            try copyLocal(url, to: staging)
        case let .purchased(album, client, key, files):
            let songs = try await client.songs(in: album)
            var receipt = BandcampRecord(key: key, album: album.name, artist: album.artist)
            if let files {
                await progress(String(localized: "Matching with the purchased release…"))
                try Task.checkCancellation()
                try copyLocal(files, to: staging)
                unmatched = songs
                record = receipt
                break
            }
            for (index, song) in songs.enumerated() {
                try Task.checkCancellation()
                await progress(String(localized: "Downloading track \(index + 1) of \(songs.count)…"))
                try Task.checkCancellation()
                let temporary = staging.appendingPathComponent(".\(UUID().uuidString).audio")
                try await client.download(song, to: temporary)
                let format = try audioFormat(of: temporary)
                let name = String(format: "%02d ", index + 1) + safeName(song.title) + "." + format.suffix
                let audio = staging.appendingPathComponent(name)
                try fm.moveItem(at: temporary, to: audio)
                receipt.files[name] = BandcampRecord.Song(title: song.title, artist: song.artist,
                    track: song.track ?? index + 1, disc: song.discNumber, sha256: try LocalMusicStore.digest(file: audio))
            }
            record = receipt
        }

        await progress(String(localized: "Checking audio and duplicates…"))
        try Task.checkCancellation()
        let audio = try MusicFolder.audioFiles(in: staging)
        guard !audio.isEmpty else { throw BandcampError.emptySelection }
        let matchingPurchase = !unmatched.isEmpty
        if matchingPurchase && audio.count != unmatched.count { throw BandcampError.wrongRelease }
        var formats = Set<String>()
        var details = Set<String>()
        var hashes = Set<String>()
        var sizes = Set<Int>()
        for url in audio {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: url)
            guard (try? await asset.load(.isPlayable)) == true,
                  let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
                  let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0
            else { try Task.checkCancellation(); throw BandcampError.invalidAudio }
            let format = try audioFormat(of: url)
            formats.insert(format.label)
            details.insert(format.description)
            let hash = try record?.files[url.lastPathComponent]?.sha256 ?? LocalMusicStore.digest(file: url)
            if matchingPurchase, let album = record?.album {
                let song = try await match(asset, album: album, remaining: &unmatched)
                record?.files[url.lastPathComponent] = BandcampRecord.Song(title: song.title, artist: song.artist,
                    track: song.track, disc: song.discNumber, sha256: hash)
            }
            hashes.insert(hash)
            sizes.insert(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        if let record {
            guard unmatched.isEmpty, record.files.count == audio.count else { throw BandcampError.incompleteAlbum }
            try record.save(in: staging)
        }
        for file in try MusicFolder.audioFiles(in: root) {
            try Task.checkCancellation()
            if let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, sizes.contains(size),
               try hashes.contains(LocalMusicStore.digest(file: file)) { throw BandcampError.duplicate }
        }
        try Task.checkCancellation()
        do { try fm.moveItem(at: staging, to: destination) }
        catch CocoaError.fileWriteFileExists { throw BandcampError.duplicate }
        catch { throw BandcampError.cannotWrite }
        return Result(directory: destination, names: Set(audio.map(\.lastPathComponent)),
                      formats: formats.sorted(), audioDetails: details.sorted())
    }

    /// Only attach a receipt to an album explicitly chosen by the listener.
    /// Prefer tags, accepting Bandcamp's artist - album - track filenames for untagged files.
    private static func match(_ asset: AVURLAsset, album: String, remaining: inout [BandcampAlbum.Song]) async throws -> BandcampAlbum.Song {
        func normalized(_ value: String) -> String {
            value.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let metadata = (try? await asset.load(.commonMetadata)) ?? []
        func tag(_ key: AVMetadataKey) async -> String? {
            guard let text = try? await metadata.first(where: { $0.commonKey == key })?.load(.stringValue),
                  !text.isEmpty else { return nil }
            return normalized(text)
        }
        let parts = asset.url.deletingPathExtension().lastPathComponent.components(separatedBy: " - ")
        let expected = normalized(album)
        let recorded = await tag(.commonKeyAlbumName)
        let fromFilename = parts.count >= 3 && normalized(parts.dropFirst().dropLast().joined()) == expected
        guard !expected.isEmpty, recorded.map({ $0 == expected }) ?? fromFilename else {
            throw BandcampError.wrongRelease
        }
        let title = await tag(.commonKeyTitle)
        let last = parts.last ?? ""
        let number = last.prefix(while: \.isNumber)
        let unnumbered = last.dropFirst(number.count).drop(while: { $0.isWhitespace || $0 == "." })
        let trackName = normalized(String(unnumbered))
        let matches = remaining.indices.filter { index in
            let value = normalized(remaining[index].title)
            return !value.isEmpty && (title.map { $0 == value } ?? (value == trackName || value == normalized(last)))
        }
        guard matches.count == 1, let index = matches.first else { throw BandcampError.wrongRelease }
        return remaining.remove(at: index)
    }

    private static func safeName(_ text: String) -> String {
        let unsafe = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))
        var name = String(text.prefix(180)).components(separatedBy: unsafe).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        while name.utf8.count > 180 { name.removeLast() }
        return name.isEmpty ? "Bandcamp" : name
    }

    static func audioFormat(of file: URL) throws -> (suffix: String, label: String, description: String) {
        var handle: AudioFileID?
        guard AudioFileOpenURL(file as CFURL, .readPermission, 0, &handle) == noErr,
              let handle else { throw BandcampError.invalidAudio }
        defer { AudioFileClose(handle) }
        var container: AudioFileTypeID = 0
        var length = UInt32(MemoryLayout.size(ofValue: container))
        var format = AudioStreamBasicDescription()
        var formatSize = UInt32(MemoryLayout.size(ofValue: format))
        guard AudioFileGetProperty(handle, kAudioFilePropertyFileFormat, &length, &container) == noErr,
              AudioFileGetProperty(handle, kAudioFilePropertyDataFormat, &formatSize, &format) == noErr
        else { throw BandcampError.invalidAudio }
        let suffix: String
        let label: String
        switch container {
        case kAudioFileFLACType: (suffix, label) = ("flac", "FLAC")
        case kAudioFileM4AType, kAudioFileMPEG4Type:
            (suffix, label) = ("m4a", format.mFormatID == kAudioFormatAppleLossless ? "ALAC" : "M4A")
        case kAudioFileMP3Type: (suffix, label) = ("mp3", "MP3")
        case kAudioFileWAVEType: (suffix, label) = ("wav", "WAV")
        case kAudioFileAIFFType, kAudioFileAIFCType: (suffix, label) = ("aiff", "AIFF")
        case kAudioFileAAC_ADTSType: (suffix, label) = ("aac", "AAC")
        case kAudioFileCAFType: (suffix, label) = ("caf", "CAF")
        default: throw BandcampError.incompatibleFormat
        }
        var bits = format.mBitsPerChannel
        if [kAudioFormatAppleLossless, kAudioFormatFLAC].contains(format.mFormatID) {
            switch format.mFormatFlags {
            case kAppleLosslessFormatFlag_16BitSourceData: bits = 16
            case kAppleLosslessFormatFlag_20BitSourceData: bits = 20
            case kAppleLosslessFormatFlag_24BitSourceData: bits = 24
            case kAppleLosslessFormatFlag_32BitSourceData: bits = 32
            default: break
            }
        }
        var info = [label]
        if bits > 0 { info.append("\(bits) bit") }
        if format.mSampleRate > 0 { info.append(String(format: "%g kHz", format.mSampleRate / 1000)) }
        return (suffix, label, info.joined(separator: " "))
    }

    private static func copyLocal(_ url: URL, to staging: URL) throws {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        let values = try url.resourceValues(forKeys: keys)
        guard values.isSymbolicLink == false else { throw BandcampError.invalidAudio }
        if values.isDirectory == true {
            var failed = false
            guard let items = fm.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                             errorHandler: { _, _ in failed = true; return false })
            else { throw BandcampError.emptySelection }
            while let file = items.nextObject() as? URL {
                try Task.checkCancellation()
                let item = try file.resourceValues(forKeys: keys)
                guard item.isSymbolicLink == false else { throw BandcampError.invalidAudio }
                guard item.isRegularFile == true, let target = try target(file.lastPathComponent, in: staging) else { continue }
                try fm.copyItem(at: file, to: target)
            }
            if failed { throw BandcampError.incompleteAlbum }
        } else if values.isRegularFile == true && url.pathExtension.lowercased() == "zip" {
            do { try extractZip(url, to: staging) }
            catch let error as BandcampError { throw error }
            catch { try Task.checkCancellation(); throw BandcampError.invalidArchive }
        } else if values.isRegularFile == true, let output = try target(url.lastPathComponent, in: staging) {
            try fm.copyItem(at: url, to: output)
        } else { throw BandcampError.emptySelection }
    }

    /// Flatten album downloads. Never use archive paths to create directories, links or executable files.
    private static func target(_ name: String, in staging: URL) throws -> URL? {
        let suffix = (name as NSString).pathExtension.lowercased()
        if !MusicFolder.audioExtensions.contains(suffix) &&
            !["cover.jpg", "cover.png", "folder.jpg", "folder.png"].contains(name.lowercased()) {
            if ["opus", "ogg", "wma"].contains(suffix) || UTType(filenameExtension: suffix)?.conforms(to: .audio) == true {
                throw BandcampError.incompatibleFormat
            }
            return nil
        }
        let url = staging.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw BandcampError.duplicate }
        return url
    }

    /// The ZIPFoundation iterator can return nil for an unreadable entry. Check its
    /// count against the single-disk end record before accepting a partial album.
    private static func expectedEntryCount(_ url: URL) throws -> Int {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        let tailLength = Int(min(length, 22 + UInt64(UInt16.max)))
        try handle.seek(toOffset: length - UInt64(tailLength))
        guard let data = try handle.read(upToCount: tailLength),
              let marker = data.range(of: Data([0x50, 0x4b, 0x05, 0x06]), options: .backwards),
              marker.lowerBound + 22 <= data.count else { throw BandcampError.invalidArchive }
        func word(_ offset: Int) -> Int {
            let index = marker.lowerBound + offset
            return Int(data[index]) | (Int(data[index + 1]) << 8)
        }
        let entries = word(10)
        guard word(4) == 0, word(6) == 0, word(8) == entries, entries <= 4096,
              marker.lowerBound + 22 + word(20) == tailLength else { throw BandcampError.invalidArchive }
        return entries
    }

    private static func extractZip(_ url: URL, to staging: URL) throws {
        let expected = try expectedEntryCount(url)
        let archive = try Archive(url: url, accessMode: .read)
        var remaining: UInt64 = 16 * 1024 * 1024 * 1024
        var entries = 0
        for entry in archive {
            try Task.checkCancellation()
            entries += 1
            let parts = entry.path.split(separator: "/")
            guard entries <= expected, entry.type != .symlink, !entry.path.hasPrefix("/"), !entry.path.contains("\\"),
                  !entry.path.utf8.contains(0), !parts.contains("..") else { throw BandcampError.invalidArchive }
            guard entry.type == .file, let name = parts.last,
                  !parts.contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }),
                  let output = try target(String(name), in: staging) else { continue }
            guard entry.uncompressedSize <= remaining else { throw BandcampError.invalidArchive }
            try Data().write(to: output, options: .withoutOverwriting)
            let handle = try FileHandle(forWritingTo: output)
            defer { try? handle.close() }
            var written: UInt64 = 0
            let crc = try archive.extract(entry, bufferSize: 262_144) { data in
                try Task.checkCancellation()
                written += UInt64(data.count)
                guard written <= entry.uncompressedSize else { throw BandcampError.invalidArchive }
                try handle.write(contentsOf: data)
            }
            guard crc == entry.checksum, written == entry.uncompressedSize else { throw BandcampError.invalidArchive }
            remaining -= written
        }
        guard entries == expected else { throw BandcampError.invalidArchive }
    }
}
#endif
