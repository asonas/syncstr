import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Search plugins are compiled into the app. Register only providers allowed for this build.
protocol ArtworkSearchPlugin {
    var name: String { get }
    func search(_ text: String) async throws -> [ArtworkSearchResult]
    func frontImage(_ id: String) async throws -> Data
}

enum ArtworkSearchPlugins {
    static func available() -> (any ArtworkSearchPlugin)? {
#if DEBUG
        MusicBrainzArtworkSearch()
#else
        nil
#endif
    }
}

struct ArtworkSearchResult: Identifiable, Equatable {
    let id: String
    let title: String
    let artist: String
    let details: String
    let thumbnail: URL
}

enum ArtworkChangeFailure {
    /// A host from before the write route answers 404 for the whole path, the same as for an unknown album.
    static func message(_ error: Error) -> String {
        if case HostAPIError.notFound = error {
            return String(localized: "This host doesn't support changing artwork, or the album wasn't found.")
        }
        return error.localizedDescription
    }
}

struct ArtworkPickerSheet: View {
    @ObservedObject var library: Library
    let album: Album
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var results: [ArtworkSearchResult] = []
    @State private var selection: ArtworkSearchResult.ID?
    @State private var searched = false
    @State private var working = false
    @State private var failure: String?
    private let plugin: (any ArtworkSearchPlugin)?

    init(library: Library, album: Album, plugin: (any ArtworkSearchPlugin)? = ArtworkSearchPlugins.available()) {
        self.plugin = plugin
        self.library = library
        self.album = album
        _query = State(initialValue: album.title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Artwork for \"\(album.title)\"").font(.headline)
            if let plugin {
                HStack {
                    TextField("Search with \(plugin.name)", text: $query).onSubmit(search)
                        // Return while editing searches; it must not apply a release picked before the edit.
                        .disabled(working)
                        .onChange(of: query) { selection = nil; results = []; searched = false; failure = nil }
                    Button("Search", action: search).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || working)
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
                        Text("No matching releases.").foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("The image you choose is saved on the host and shown on devices that use the same library.")
                    .foregroundStyle(.secondary)
            }
            if let failure {
                Text(failure).font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Choose File…", action: chooseFile)
                if library.hasChosenArtwork(album.id) {
                    Button("Revert to Automatic") { apply { nil } }
                }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if let plugin {
                    Button("Use This Artwork") {
                        guard let release = selection else { return }
                        apply { try await plugin.frontImage(release) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil)
                }
            }
            .disabled(working)
        }
        .padding(20)
        .frame(width: 560, height: plugin == nil ? nil : 520)
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard let plugin, !working, !text.isEmpty else { return }
        working = true
        failure = nil
        Task {
            defer { working = false }
            do {
                results = try await plugin.search(text)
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
