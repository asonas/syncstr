import SwiftUI

struct SettingsView: View {
    @ObservedObject var library: Library
    @State private var hostSetup: HostSetupRequest?
    @State private var sharing = false
    @State private var selectedTab = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("General", image: "regen-settings", value: 0) {
                settingsForm {
                    Section { AppearanceSettings() }
                    SupportLinks()
                    Section { AppVersionRow() }
                }
            }
            Tab("Library", image: "regen-layers", value: 1) {
                settingsForm {
                    if let folder = library.musicFolder {
                        Section {
                            LabeledContent("Music Folder on This Mac") {
                                HStack(spacing: 8) {
                                    MacIcon("folder").foregroundStyle(Studio.signal)
                                    Text(folder.name).lineLimit(1).truncationMode(.middle).syncstrHelp(folder.access.url.path)
                                }
                            }
                            LabeledContent("Tracks", value: String(localized: "\(library.tracks.count) tracks", comment: "Track count in Settings."))
                        }
                        Section {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Listen on Your Other Devices").fontWeight(.medium)
                                    Text("Tracks on this Mac aren't shared automatically.").foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("View Setup Steps…") { sharing = true }
                                    .buttonStyle(OnboardingButton(width: 144, primary: false, height: 36))
                            }
                        }
                    } else if library.transfer.hostConnection != nil {
                        Section { HostConnectionSettings(library: library) { hostSetup = $0 } }
                            .buttonStyle(.borderless)
                    }
                } footer: {
                    HStack(spacing: 16) {
                        Button("Choose Folder…") { library.chooseMusicFolder { dismiss() } }
                            .buttonStyle(.link).foregroundStyle(Studio.signal)
                            .disabled(library.folderSetup != nil || library.restoringSession || library.transfer.busy)
                        if library.transfer.hostConnection == nil {
                            Button("Connect to a Library on Another Device…") { hostSetup = HostSetupRequest() }
                                .buttonStyle(.link).foregroundStyle(Studio.signal)
                                .disabled(library.folderSetup != nil || library.restoringSession || library.transfer.busy)
                        }
                        Spacer()
                        Button("Done") { dismiss() }.buttonStyle(OnboardingButton(width: 96, height: 32))
                    }
                }
            }
            Tab("Storage", image: "settings-disk", value: 2) {
                settingsForm {
                    SavedMusicSettingsSection(library: library)
                    PlaybackCacheSettingsSection(library: library)
                }
            }
            Tab("Advanced", image: "regen-activity", value: 3) {
                PlaybackDiagnosticList(recorder: library.diagnostics)
            }
        }
        .frame(width: 560)
        .frame(minHeight: 360)
        .syncstrTooltips()
        .navigationTitle("Settings")
        .onChange(of: library.showLibrarySettings, initial: true) { _, show in
            if show { selectedTab = 1; library.showLibrarySettings = false }
        }
        .sheet(isPresented: $sharing) { SetupGuide { sharing = false } }
        .sheet(item: $hostSetup) { HostConnectionView(transfer: library.transfer, request: $0) }
    }

    private func settingsForm<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Form {
            content()
            if let message = library.message { Section { Text(message).textSelection(.enabled) } }
        }
        .formStyle(.grouped)
    }

    /// The footer sits below the grouped panels, as in the Library tab of the Elyx settings design.
    private func settingsForm<Content: View, Footer: View>(@ViewBuilder _ content: () -> Content,
                                                          @ViewBuilder footer: () -> Footer) -> some View {
        Form {
            content()
            if let message = library.message { Section { Text(message).textSelection(.enabled) } }
            Section { } footer: { footer() }
        }
        .formStyle(.grouped)
    }
}
