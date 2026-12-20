import SwiftUI

extension Library {
    func chooseMusicFolder(onSelection: @escaping () -> Void = {}) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "開く"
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

    private let steps = [
        ("ホストを用意する", "MacやNASにSyncstr Headlessを設定し、聴きたい曲を登録します。\n曲を聴くときはホストの電源を入れておきます。"),
        ("Tailscaleで端末をつなぐ", "両方の端末を同じTailscaleネットワークに接続します。\nホストでTailscale Serveを設定し、HTTPSアドレスを確認します。"),
        ("聴きたい端末でSyncstrを開く", "「別の端末のライブラリに接続」からアドレスを入力し、\nライブラリ名を確認して接続します。")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            VStack(alignment: .leading, spacing: 8) {
                Text("ほかの端末でも音楽を聴く")
                    .font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text("曲を共有するには、音楽を配信する端末（ホスト）が必要です。").foregroundStyle(Studio.fog)
            }
            VStack(alignment: .leading, spacing: 20) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 16) {
                        Text("\(index + 1)").foregroundStyle(Studio.signal)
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
                Button("設定に戻る", action: goBack)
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

    static func heading(_ text: String, size: CGFloat) -> some View {
        Text(text).font(.system(size: size, weight: .bold)).tracking(-0.03 * size).lineSpacing(0.35 * size - 4)
            .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
    }

    static func copy(_ text: String) -> some View {
        Text(text).font(.system(size: 15)).lineSpacing(5).foregroundStyle(Studio.fog)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.link).font(.system(size: 14)).foregroundStyle(Studio.signal)
    }
}

/// Steps for reaching a library that another device hosts, shown in place of the address step.
struct HostConnectionHelp: View {
    let goBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SetupStep.heading("別の端末のライブラリを開く方法", size: 23)
            ForEach(Array([
                "音楽を管理している端末で、Syncstrのホストのアドレスを確認します。",
                "Tailscaleを使う場合は、両方の端末で同じネットワークに接続します。",
                "前の画面でアドレスを入力し、ライブラリの名前を確認してから接続します。"
            ].enumerated()), id: \.offset) { index, step in
                Text("\(index + 1)　\(step)").font(.system(size: 14)).lineSpacing(5).foregroundStyle(Studio.fog)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SetupStep.link("アドレス入力に戻る", action: goBack)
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
            Text("Syncstr").font(.system(size: 25, weight: .bold)).tracking(-0.75)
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
            retry("「\(name)」に曲が見つかりません", detail: "音楽ファイルが入ったフォルダを選んでください。")
        case .failure(let title):
            retry(title, detail: "フォルダの場所とアクセス権を確認し、もう一度選んでください。")
        case nil:
            if let hostSetup {
                HostConnectionView(transfer: library.transfer, request: hostSetup, close: closeHost)
            } else { welcome }
        }
    }

    private func choose(_ label: String) -> some View {
        Button(label) { library.chooseMusicFolder() }
            .buttonStyle(OnboardingButton(width: 200)).keyboardShortcut(.defaultAction)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            SetupStep.heading("このMacの音楽を聴く", size: 26)
            SetupStep.copy("フォルダを選ぶと、曲がアルバムやアーティストごとに並びます。元のファイルは移動もコピーもしません。")
            VStack(alignment: .leading, spacing: 20) {
                choose("フォルダを選ぶ…")
                SetupStep.link("別の端末のライブラリに接続…", action: connect)
#if DEBUG
                SetupStep.link("Bandcampで音楽を探す…", action: explore).accessibilityIdentifier("bandcamp-open")
#endif
            }.padding(.top, 16)
        }
        .frame(width: SetupStep.width, alignment: .leading)
    }

    private func scanning(name: String, done: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            SetupStep.heading("曲を読み込んでいます", size: 24)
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
            }.accessibilityLabel("読み込み状況")
            HStack {
                Text(total == 0 ? "音楽ファイルを探しています…" : "\(done.formatted()) / \(total.formatted()) 曲")
                    .monospacedDigit().foregroundStyle(Studio.fog)
                Spacer()
                Button("キャンセル", action: library.cancelFolderSetup)
                    .buttonStyle(OnboardingButton(width: 112, primary: false)).keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: SetupStep.width, alignment: .leading)
    }

    private func retry(_ heading: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            SetupStep.heading(heading, size: 24)
            SetupStep.copy(detail)
            VStack(alignment: .leading, spacing: 20) {
                choose("別のフォルダを選ぶ…")
                SetupStep.link(library.connected ? "ライブラリに戻る" : "最初の画面に戻る", action: library.cancelFolderSetup)
                    .keyboardShortcut(.cancelAction)
            }.padding(.top, 16)
        }
        .frame(width: SetupStep.width, alignment: .leading)
    }
}
