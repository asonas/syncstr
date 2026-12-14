import SwiftUI

struct SettingsView: View {
    @ObservedObject var library: Library
    @State private var hostSetup: HostSetupRequest?
    @State private var sharing = false
    @State private var selectedTab = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("一般", systemImage: "gearshape", value: 0) {
                settingsForm {
                    Section { AppearanceSettings() }
                    SupportLinks()
                    Section { AppVersionRow() }
                }
            }
            Tab("ライブラリ", systemImage: "music.note.house", value: 1) {
                settingsForm {
                    if let folder = library.musicFolder {
                        Section {
                            LabeledContent("このMacの音楽フォルダ") {
                                HStack(spacing: 8) {
                                    MacIcon("folder").foregroundStyle(Studio.signal)
                                    Text(folder.name).lineLimit(1).truncationMode(.middle).syncstrHelp(folder.access.url.path)
                                }
                            }
                            LabeledContent("曲数", value: "\(library.tracks.count)曲")
                        }
                        Section {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("ほかの端末でも音楽を聴く").fontWeight(.medium)
                                    Text("このMacの曲は自動では共有されません。").foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("設定方法を見る…") { sharing = true }
                                    .buttonStyle(OnboardingButton(width: 144, primary: false))
                            }
                        }
                    } else if library.transfer.hostConnection != nil {
                        LibrarySettingsSection(library: library) { hostSetup = $0 }
                    }
                    HStack(spacing: 16) {
                        Button("フォルダを選ぶ…") { library.chooseMusicFolder { dismiss() } }
                            .buttonStyle(.link).foregroundStyle(Studio.signal)
                            .disabled(library.folderSetup != nil || library.restoringSession || library.transfer.busy)
                        if library.transfer.hostConnection == nil {
                            Button("別の端末のライブラリに接続…") { hostSetup = HostSetupRequest() }
                                .buttonStyle(.link).foregroundStyle(Studio.signal)
                                .disabled(library.folderSetup != nil || library.restoringSession || library.transfer.busy)
                        }
                        Spacer()
                        Button("完了") { dismiss() }.buttonStyle(OnboardingButton(width: 96))
                    }
                }
            }
            Tab("保存と容量", systemImage: "internaldrive", value: 2) {
                settingsForm {
                    SavedMusicSettingsSection(library: library)
                    PlaybackCacheSettingsSection(library: library)
                }
            }
            Tab("詳細", systemImage: "stethoscope", value: 3) {
                PlaybackDiagnosticList(recorder: library.diagnostics)
            }
        }
        .frame(width: 560)
        .frame(minHeight: 360)
        .syncstrTooltips()
        .navigationTitle("設定")
        .onChange(of: library.showLibrarySettings, initial: true) { _, show in
            if show { selectedTab = 1; library.showLibrarySettings = false }
        }
        .sheet(isPresented: $sharing) { SetupGuide(sharing: true) { sharing = false } }
        .sheet(item: $hostSetup) { HostConnectionView(transfer: library.transfer, request: $0) }
    }

    private func settingsForm<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Form {
            content()
            if let message = library.message { Section { Text(message).textSelection(.enabled) } }
        }
        .formStyle(.grouped)
    }
}
