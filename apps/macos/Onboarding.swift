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
    var height: CGFloat = 38
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .frame(minWidth: width, minHeight: height)
            .foregroundStyle(primary ? Color.white : AppearanceColors.primary)
            .background(primary ? Studio.button : Studio.control, in: Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
    }
}

struct SetupGuide: View {
    let goBack: () -> Void

    private let steps: [(LocalizedStringKey, LocalizedStringKey)] = [
        ("Set Up a Host", "Set up Syncstr Headless on a Mac or NAS and add the music you want to hear.\nKeep the host powered on while you listen."),
        ("Connect Your Devices with Tailscale", "Connect both devices to the same Tailscale network.\nSet up Tailscale Serve on the host and note its HTTPS address."),
        ("Open Syncstr on the Device You Listen On", "Choose \"Connect to a Library on Another Device,\" enter the address,\nconfirm the library name, and connect.")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Listen on Your Other Devices")
                    .font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text("To share music, you need a device that serves it (the host).").foregroundStyle(Studio.fog)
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
                Spacer()
                Button("Back to Setup", action: goBack)
                    .buttonStyle(OnboardingButton(width: 136)).keyboardShortcut(.defaultAction)
            }
        }
        .font(.system(size: 14)).padding(32)
        .frame(width: 576).frame(minHeight: 484)
        .onExitCommand(perform: goBack)
    }
}

/// Text and controls of the Elyx desktop setup steps, shared by onboarding and host connection.
enum SetupStep {
    static let width: CGFloat = 372

    static func heading(_ text: LocalizedStringKey, size: CGFloat) -> some View {
        Text(text).font(.system(size: size, weight: .bold)).tracking(-0.03 * size).lineSpacing(0.35 * size - 4)
            .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
    }

    static func copy(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.system(size: 15)).lineSpacing(5).foregroundStyle(Studio.fog)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func link(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.link).font(.system(size: 14)).foregroundStyle(Studio.signal)
    }
}

/// Steps for reaching a library that another device hosts, shown in place of the address step.
struct HostConnectionHelp: View {
    let goBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SetupStep.heading("How to Open a Library on Another Device", size: 23)
            ForEach(Array(([
                "Find the Syncstr host address on the device that manages your music.",
                "If you use Tailscale, connect both devices to the same network.",
                "Enter the address on the previous screen, check the library name, then connect."
            ] as [LocalizedStringKey]).enumerated()), id: \.offset) { index, step in
                (Text(verbatim: "\(index + 1)　") + Text(step)).font(.system(size: 14)).lineSpacing(5).foregroundStyle(Studio.fog)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SetupStep.link("Back to Address Entry", action: goBack)
        }
        .frame(width: SetupStep.width, alignment: .leading)
        .onExitCommand(perform: goBack)
    }
}

struct OnboardingView: View {
    @ObservedObject var library: Library
#if DEBUG
    let explore: () -> Void
#endif
    let connect: () -> Void
    /// Host connection steps replace the welcome step in the same window.
    let hostSetup: HostSetupRequest?
    let closeHost: () -> Void

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                if geometry.size.width >= 800 {
                    visual.frame(width: 372).frame(maxHeight: .infinity).background(Studio.carbon)
                    step.padding(.leading, 48).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                } else {
                    VStack(spacing: 32) {
                        brand
                        step
                    }
                    .padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .font(.system(size: 14))
        .background(Studio.graphite)
        .ignoresSafeArea(.container, edges: .top)
    }

    private static let logo = Bundle.main.url(forResource: "logo", withExtension: "svg").flatMap(NSImage.init(contentsOf:))

    private var brand: some View {
        HStack(spacing: 8) {
            if let logo = Self.logo {
                Image(nsImage: logo).resizable().frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
            }
            Text(verbatim: "Syncstr").font(.system(size: 25, weight: .bold)).tracking(-0.75)
        }
    }

    private var visual: some View {
        VStack(spacing: 60) {
            brand
            // AppKit clips the SVG's rotated groups. Use a 2x render of desktop/assets/sleeves.svg.
            Image("OnboardingSleeves").resizable().scaledToFit().frame(width: 344).accessibilityHidden(true)
        }
    }

    @ViewBuilder private var step: some View {
        switch library.folderSetup {
        case .scanning(let name, let done, let total): scanning(name: name, done: done, total: total)
        case .empty(let name):
            retry("No Tracks Found in \"\(name)\"", detail: "Choose a folder that contains music files.")
        case .failure(let title):
            retry("\(title)", detail: "Check the folder's location and permissions, then choose it again.")
        case nil:
            if let hostSetup {
                HostConnectionView(transfer: library.transfer, request: hostSetup, close: closeHost)
            } else { welcome }
        }
    }

    private func choose(_ label: LocalizedStringKey) -> some View {
        Button(label) { library.chooseMusicFolder() }
            .buttonStyle(OnboardingButton(width: 200)).keyboardShortcut(.defaultAction)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            SetupStep.heading("Listen to Music on This Mac", size: 26)
            SetupStep.copy("Choose a folder to browse your tracks by album and artist. Your original files are never moved or copied.")
            VStack(alignment: .leading, spacing: 20) {
                choose("Choose Folder…")
                SetupStep.link("Connect to a Library on Another Device…", action: connect)
#if DEBUG
                SetupStep.link("Find Music on Bandcamp…", action: explore).accessibilityIdentifier("bandcamp-open")
#endif
            }.padding(.top, 16)
        }
        .frame(width: SetupStep.width, alignment: .leading)
    }

    private func scanning(name: String, done: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            SetupStep.heading("Loading Tracks", size: 24)
            HStack(spacing: 8) {
                MacIcon("folder", size: 22).foregroundStyle(Studio.signal)
                Text(name).font(.system(size: 16)).lineLimit(1).truncationMode(.middle)
            }
            Group {
                if total == 0 {
                    ProgressView().progressViewStyle(.linear).tint(Studio.signal)
                } else {
                    // Native progress animation lags behind frequent scan updates.
                    GeometryReader { bar in
                        Studio.signal.frame(width: bar.size.width * CGFloat(done) / CGFloat(total))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    .frame(height: 6).background(Studio.control, in: RoundedRectangle(cornerRadius: 3))
                    .accessibilityRepresentation { ProgressView(value: Double(done), total: Double(total)) }
                }
            }.accessibilityLabel("Loading Progress")
            HStack {
                (total == 0 ? Text("Looking for music files…") : Text("\(done) / \(total) tracks"))
                    .monospacedDigit().foregroundStyle(Studio.fog)
                Spacer()
                Button("Cancel", action: library.cancelFolderSetup)
                    .buttonStyle(OnboardingButton(width: 112, primary: false)).keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: SetupStep.width, alignment: .leading)
    }

    private func retry(_ heading: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            SetupStep.heading(heading, size: 24)
            SetupStep.copy(detail)
            VStack(alignment: .leading, spacing: 20) {
                choose("Choose Another Folder…")
                SetupStep.link(library.connected ? "Back to Library" : "Back to Start", action: library.cancelFolderSetup)
                    .keyboardShortcut(.cancelAction)
            }.padding(.top, 16)
        }
        .frame(width: SetupStep.width, alignment: .leading)
    }
}
