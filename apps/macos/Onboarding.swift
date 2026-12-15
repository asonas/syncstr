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

    private var steps: [(String, String)] {
        if sharing {
            return [
                ("ホストを用意する", "MacやNASにSyncstr Headlessを設定し、聴きたい曲を登録します。\n曲を聴くときはホストの電源を入れておきます。"),
                ("Tailscaleで端末をつなぐ", "両方の端末を同じTailscaleネットワークに接続します。\nホストでTailscale Serveを設定し、HTTPSアドレスを確認します。"),
                ("聴きたい端末でSyncstrを開く", "「別の端末のライブラリに接続」からアドレスを入力し、\nライブラリ名を確認して接続します。")
            ]
        }
        return [
            ("ホストのアドレスを確認する", "音楽を共有している端末（ホスト）の管理者に、\nSyncstrの接続用アドレスを確認してください。"),
            ("このMacからホストに接続できるようにする", "Tailscaleを使っている場合は、このMacでもオンにします。"),
            ("ライブラリを開く", "アドレスを入力して「ライブラリを確認」を選びます。\n表示されたライブラリ名が合っていれば「接続」を押します。")
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            VStack(alignment: .leading, spacing: 8) {
                Text(sharing ? "ほかの端末でも音楽を聴く" : "別の端末のライブラリを開く方法")
                    .font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(sharing ? "曲を共有するには、音楽を配信する端末（ホスト）が必要です。"
                     : "すでに音楽を共有している端末がある場合の手順です。").foregroundStyle(Studio.fog)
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
                if !sharing { Button("このMacの音楽を聴く") { dismiss() }.buttonStyle(.link).foregroundStyle(Studio.signal) }
                Spacer()
                Button(sharing ? "設定に戻る" : "入力に戻る", action: goBack)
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
                        retry("「\(name)」に曲が見つかりません", detail: "音楽ファイルが入ったフォルダを選んでください。")
                    case .failure(let title):
                        retry(title, detail: "フォルダの場所とアクセス権を確認し、もう一度選んでください。")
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
                    Text("Syncstr").font(.system(size: 20, weight: .semibold))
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

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 28, weight: .bold)).lineLimit(2)
            .truncationMode(.middle).frame(minHeight: 36).accessibilityAddTraits(.isHeader)
    }

    private func choose(_ label: String) -> some View {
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
                title("このMacの音楽を聴く")
                VStack(spacing: 4) {
                    Text("音楽フォルダを選ぶと、アルバムやアーティストごとに曲が並びます。").frame(minHeight: 20)
                    Text("元のファイルは移動もコピーもしません。").frame(minHeight: 20)
                }.foregroundStyle(Studio.fog)
            }
            VStack(spacing: 8) {
                choose("フォルダを選ぶ…")
                Button("別の端末のライブラリに接続…", action: connect).foregroundStyle(Studio.signal).frame(height: 36)
#if DEBUG
                Button("Bandcampで音楽を探す…", action: explore)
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
                title("曲を読み込んでいます")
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
                }.accessibilityLabel("読み込み状況")
                HStack {
                    if total == 0 { Text("音楽ファイルを探しています…") }
                    else {
                        Text("\(done) / \(total) 曲")
                        Spacer()
                        Text(Double(done) / Double(total), format: .percent.precision(.fractionLength(0))).foregroundStyle(Studio.signal)
                    }
                }.monospacedDigit().foregroundStyle(Studio.fog)
            }.frame(width: 360)
            Button("キャンセル", action: library.cancelFolderSetup)
                .buttonStyle(OnboardingButton(width: 132, primary: false)).keyboardShortcut(.cancelAction)
        }
    }

    private func retry(_ heading: String, detail: String) -> some View {
        VStack(spacing: 32) {
            VStack(spacing: 16) {
                MacIcon("folder", size: 64).foregroundStyle(Studio.fog)
                title(heading)
                Text(detail).foregroundStyle(Studio.fog)
            }
            VStack(spacing: 8) {
                choose("別のフォルダを選ぶ…")
                Button(library.connected ? "ライブラリに戻る" : "最初の画面に戻る", action: library.cancelFolderSetup)
                    .foregroundStyle(Studio.signal).frame(height: 36).keyboardShortcut(.cancelAction)
            }
        }
    }
}
