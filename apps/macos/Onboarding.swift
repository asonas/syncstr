import SwiftUI

extension Library {
    func chooseMusicFolder(onSelection: @escaping () -> Void = {}) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = String(localized: "Open", comment: "Button in the music folder open panel.")
        panel.directoryURL = musicFolder?.access.url ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            self.openMusicFolder(url)
            onSelection()
        }
    }
}

struct OnboardingButton: ButtonStyle {
    let width: CGFloat
    var primary = true
    var height: CGFloat = 36
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .frame(minWidth: width, minHeight: height)
            .foregroundStyle(primary ? Color.white : AppearanceColors.primary)
            .background(primary ? Studio.button : Studio.control, in: Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
    }
}

struct SetupGuide: View {
    let sharing: Bool
    let goBack: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var steps: [(LocalizedStringKey, LocalizedStringKey)] {
        if sharing {
            return [
                ("Set Up a Host", "Set up Syncstr Headless on a Mac or NAS and add the music you want to hear.\nKeep the host powered on while you listen."),
                ("Connect Your Devices with Tailscale", "Connect both devices to the same Tailscale network.\nSet up Tailscale Serve on the host and note its HTTPS address."),
                ("Open Syncstr on the Device You Listen On", "Choose \"Connect to a Library on Another Device,\" enter the address,\nconfirm the library name, and connect.")
            ]
        }
        return [
            ("Get the Host Address", "Ask the administrator of the device sharing the music (the host)\nfor the Syncstr connection address."),
            ("Make the Host Reachable from This Mac", "If you use Tailscale, turn it on for this Mac too."),
            ("Open the Library", "Enter the address and choose \"Check Library.\"\nIf the library name shown is correct, choose \"Connect.\"")
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            VStack(alignment: .leading, spacing: 8) {
                (sharing ? Text("Listen on Your Other Devices") : Text("How to Open a Library on Another Device"))
                    .font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                (sharing ? Text("To share music, you need a device that serves it (the host).")
                     : Text("These steps apply if a device is already sharing music.")).foregroundStyle(Studio.fog)
            }
            VStack(alignment: .leading, spacing: 20) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 16) {
                        Text(verbatim: "\(index + 1)").foregroundStyle(Studio.signal)
                            .frame(width: 32, height: 32).background(Studio.control, in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(step.0).fontWeight(.medium).frame(minHeight: 20)
                            Text(step.1).lineSpacing(4).foregroundStyle(Studio.fog).fixedSize(horizontal: false, vertical: true)
                        }
                    }.accessibilityElement(children: .combine)
                }
            }
            HStack {
                if !sharing { Button("Listen to Music on This Mac") { dismiss() }.buttonStyle(.link).foregroundStyle(Studio.signal) }
                Spacer()
                Button(action: goBack) { sharing ? Text("Back to Setup") : Text("Back to Entry") }
                    .buttonStyle(OnboardingButton(width: 136)).keyboardShortcut(.defaultAction)
            }
        }
        .font(.system(size: 14)).padding(32)
        .frame(width: 576).frame(minHeight: sharing ? 484 : 440)
        .onExitCommand(perform: goBack)
    }
}

struct OnboardingView: View {
    @ObservedObject var library: Library
#if DEBUG
    let explore: () -> Void
#endif
    let connect: () -> Void

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                Group {
                    switch library.folderSetup {
                    case .scanning(let name, let done, let total):
                        scanning(name: name, done: done, total: total)
                            .padding(.bottom, geometry.size.height >= 600 ? 64 : 0)
                    case .empty(let name):
                        retry(Text("No Tracks Found in \"\(name)\""), detail: "Choose a folder that contains music files.")
                    case .failure(let title):
                        retry(Text(verbatim: title), detail: "Check the folder's location and permissions, then choose it again.")
                    case nil:
                        welcome(compact: geometry.size.height < 620)
                    }
                }
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack(spacing: 8) {
                    if let logo = Self.logo {
                        Image(nsImage: logo).resizable().frame(width: 36, height: 36).accessibilityHidden(true)
                    }
                    Text(verbatim: "Syncstr").font(.system(size: 20, weight: .semibold))
                }
                .frame(height: 40)
                .padding(.top, geometry.size.height < 620 ? 16 : 24)
            }
        }
        .multilineTextAlignment(.center)
        .font(.system(size: 14))
        .buttonStyle(.link)
        .background(Studio.graphite)
        .ignoresSafeArea(.container, edges: .top)
    }

    private static let logo = Bundle.main.url(forResource: "logo", withExtension: "svg").flatMap(NSImage.init(contentsOf:))

    private func sleeves(scale: CGFloat) -> some View {
        // AppKit clips the SVG's rotated groups. Use a 2x render of desktop/assets/sleeves.svg.
        Image("OnboardingSleeves").resizable().scaledToFit()
            .frame(width: 440 * scale, height: 219 * scale).accessibilityHidden(true)
            .frame(height: 204 * scale, alignment: .top)
    }

    private func title(_ text: Text) -> some View {
        text.font(.system(size: 28, weight: .bold)).lineLimit(2)
            .truncationMode(.middle).frame(minHeight: 36).accessibilityAddTraits(.isHeader)
    }

    private func choose(_ label: LocalizedStringKey) -> some View {
        Button { library.chooseMusicFolder() } label: {
            HStack(spacing: 8) { MacIcon("folder"); Text(label) }
        }
        .buttonStyle(OnboardingButton(width: 236, height: 48))
        .keyboardShortcut(.defaultAction)
    }

    private func welcome(compact: Bool) -> some View {
        VStack(spacing: compact ? 20 : 32) {
            sleeves(scale: compact ? 0.75 : 1)
            VStack(spacing: 16) {
                title(Text("Listen to Music on This Mac"))
                VStack(spacing: 4) {
                    Text("Choose a music folder to browse your tracks by album and artist.").frame(minHeight: 20)
                    Text("Your original files are never moved or copied.").frame(minHeight: 20)
                }.foregroundStyle(Studio.fog)
            }
            VStack(spacing: 8) {
                choose("Choose Folder…")
                Button("Connect to a Library on Another Device…", action: connect).foregroundStyle(Studio.signal).frame(height: 36)
#if DEBUG
                Button("Find Music on Bandcamp…", action: explore)
                    .foregroundStyle(Studio.signal).frame(height: 32)
                    .accessibilityIdentifier("bandcamp-open")
#endif
            }
        }.padding(.top, 48)
    }

    private func scanning(name: String, done: Int, total: Int) -> some View {
        VStack(spacing: 32) {
            sleeves(scale: 0.7)
            VStack(spacing: 16) {
                title(Text("Loading Tracks"))
                HStack(spacing: 8) {
                    MacIcon("folder").foregroundStyle(Studio.signal)
                    Text(name).lineLimit(1).truncationMode(.middle).foregroundStyle(Studio.fog)
                }
            }
            VStack(spacing: 8) {
                Group {
                    if total == 0 {
                        ProgressView().progressViewStyle(.linear).tint(Studio.button)
                    } else {
                        // Native progress animation lags behind frequent scan updates.
                        GeometryReader { bar in
                            Studio.button.frame(width: bar.size.width * CGFloat(done) / CGFloat(total))
                        }
                        .frame(height: 8).background(Studio.control).clipShape(Capsule())
                        .accessibilityRepresentation { ProgressView(value: Double(done), total: Double(total)) }
                    }
                }.accessibilityLabel("Loading Progress")
                HStack {
                    if total == 0 { Text("Looking for music files…") }
                    else {
                        Text("\(done) / \(total) tracks")
                        Spacer()
                        Text(Double(done) / Double(total), format: .percent.precision(.fractionLength(0))).foregroundStyle(Studio.signal)
                    }
                }.monospacedDigit().foregroundStyle(Studio.fog)
            }.frame(width: 360)
            Button("Cancel", action: library.cancelFolderSetup)
                .buttonStyle(OnboardingButton(width: 132, primary: false)).keyboardShortcut(.cancelAction)
        }
    }

    private func retry(_ heading: Text, detail: LocalizedStringKey) -> some View {
        VStack(spacing: 32) {
            VStack(spacing: 16) {
                MacIcon("folder", size: 64).foregroundStyle(Studio.fog)
                title(heading)
                Text(detail).foregroundStyle(Studio.fog)
            }
            VStack(spacing: 8) {
                choose("Choose Another Folder…")
                Button(action: library.cancelFolderSetup) { library.connected ? Text("Back to Library") : Text("Back to Start") }
                    .foregroundStyle(Studio.signal).frame(height: 36).keyboardShortcut(.cancelAction)
            }
        }
    }
}
