import SwiftUI

struct LibrarySettingsSection: View {
    @ObservedObject var library: Library
    let open: (HostSetupRequest) -> Void

    var body: some View {
        Section("Library") { HostConnectionSettings(library: library, open: open) }
    }
}

struct SavedMusicSettingsSection: View {
    @ObservedObject var library: Library
    @State private var confirming = false

    private var saved: SavedAudioSummary { library.transfer.savedAudio }
    private var hasAnythingToDelete: Bool {
        !saved.pins.isEmpty || saved.unpinnedFiles > 0 || !library.transfer.saveRequests.isEmpty
    }

    var body: some View {
        Section("Saved Music") {
#if os(iOS)
            Toggle("Transfer Automatically on Cellular", isOn: Binding(get: { library.transfer.automaticCellular },
                                                       set: library.transfer.setAutomaticCellular))
#endif
            LabeledContent("Used", value: ByteCountFormatter.string(fromByteCount: saved.bytes, countStyle: .decimal))
            Button(Self.deleteAllTitle, role: .destructive) { confirming = true }
                .disabled(!hasAnythingToDelete)
                .alert("Delete All Saved Music?", isPresented: $confirming) {
                    Button("Cancel", role: .cancel) {}
                    Button("Delete All", role: .destructive) { Task { await library.removeAllSavedMusic() } }
                } message: {
                    Text(saved.pins.isEmpty
                     ? String(localized: "This deletes pending saves and any saved data left on this device. Playback stops if a saved track is playing. The tracks remain in the host's library.")
                     : String(localized: "This deletes \(saved.pins.count) tracks from this device. Playback stops if a saved track is playing. The tracks remain in the host's library."))
                }
        }
        .task { await library.transfer.refreshSavedAudio() }
    }

#if os(macOS)
    private static let deleteAllTitle: LocalizedStringKey = "Delete All Saved Music…"
#else
    private static let deleteAllTitle: LocalizedStringKey = "Delete All Saved Music"
#endif
}

struct PlaybackCacheSettingsSection: View {
    @ObservedObject var library: Library

    private var cache: PlaybackCache { library.transfer.playbackCache }

    var body: some View {
        Section("Playback Cache") {
            LabeledContent("Limit") {
                HStack {
                    Text(verbatim: "\(cache.limitGB) GB")
                    let limit = Binding(
                        get: { cache.limitGB },
                        set: { (value: Int) in
                            do {
                                try cache.setLimit(value) { error in
                                    library.message = String(localized: "Couldn't clean up the cache. \(error.localizedDescription)")
                                }
                                library.objectWillChange.send()
                                Task { await cache.maintenance?.value; library.objectWillChange.send() }
                            } catch { library.message = String(localized: "Couldn't change the cache size. \(error.localizedDescription)") }
                        }
                    )
#if os(macOS)
                    // The Elyx settings design draws the stepper as a horizontal − | + pair.
                    ControlGroup {
                        Button { limit.wrappedValue -= 1 } label: { Image(systemName: "minus") }
                            .disabled(cache.limitGB <= 1).accessibilityLabel("Decrease Limit")
                        Button { limit.wrappedValue += 1 } label: { Image(systemName: "plus") }
                            .disabled(cache.limitGB >= 1000).accessibilityLabel("Increase Limit")
                    }
                    .controlGroupStyle(.navigation).fixedSize()
#else
                    Stepper("Limit", value: limit, in: 1...1000).labelsHidden()
#endif
                }
            }
            LabeledContent("Used", value: ByteCountFormatter.string(fromByteCount: cache.usedBytes, countStyle: .decimal))
            Button("Clear Cache") {
                Task {
                    do { try await cache.clear() }
                    catch { library.message = String(localized: "Couldn't clear the cache. \(error.localizedDescription)") }
                    library.objectWillChange.send()
                }
            }
            // While a track is being prepared its file is verified before it becomes the protected one.
            .disabled(cache.usedBytes == 0 || library.loading)
        }
    }
}

struct SupportLinks: View {
    var body: some View {
        Section {
            link("Support & Contact", URL(string: "https://ason.as/syncstr/support/")!)
            link("Privacy Policy", URL(string: "https://ason.as/syncstr/toc/")!)
        }
    }

    @ViewBuilder
    private func link(_ title: LocalizedStringKey, _ destination: URL) -> some View {
#if os(macOS)
        Link(destination: destination) {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: "arrow.up.right").accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
#else
        Link(title, destination: destination)
#endif
    }
}

struct AppVersionRow: View {
    var body: some View { LabeledContent("Version", value: Self.version) }

    static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "-"
        guard let build = info["CFBundleVersion"] as? String, build != short else { return short }
        return "\(short) (\(build))"
    }
}
