import SwiftUI
#if os(iOS)
import AVFoundation
import VisionKit
#endif

final class HostSetupRequest: ObservableObject, Identifiable {
    @Published var input: HostInput?
    init(input: HostInput? = nil) {
        self.input = input
    }
}

struct HostConnectionView: View {
    @ObservedObject var transfer: LocalTransfer
    @ObservedObject var request: HostSetupRequest
    /// Set when the steps sit inside another view instead of a sheet.
    var close: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @StateObject private var flow = HostConnectionFlow()
    @State private var address = ""

    private var sampleButton: some View {
        Button("サンプルライブラリを試す") {
            read(.text(HostAddress.samples.origin.absoluteString))
        }
        .accessibilityIdentifier("open-sample-library")
    }
    @State private var reading: Task<Void, Never>?
    private var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var submitting: Bool {
        if case .connecting = flow.phase { return true }
        return false
    }
#if os(iOS)
    @State private var scanning = false
    @State private var cameraDenied = false
#else
    @State private var showingHelp = false
    @FocusState private var editingAddress: Bool
#endif

    var body: some View {
        connection
            .interactiveDismissDisabled(submitting)
            .onReceive(request.$input) { input in
                guard let input else { return }
#if os(iOS)
                scanning = false
#else
                guard !submitting else { return }
                showingHelp = false
#endif
                read(input)
            }
            .onDisappear { reading?.cancel() }
    }

#if os(iOS)
    private var connection: some View {
        NavigationStack {
            Group {
                switch flow.phase {
                case .entry: entry()
                case .failure(let message): entry(error: message)
                case .reading:
                    ProgressView("ライブラリの情報を読み込み中…").frame(maxWidth: .infinity, maxHeight: .infinity)
                case .confirmation(let address, let info): confirmation(address, info: info, replacing: false)
                case .replacement(let address, let info): confirmation(address, info: info, replacing: true)
                case .connecting, .connected:
                    ProgressView("ライブラリに接続中…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(PhoneStyle.graphite)
            .toolbar {
                // The design draws only a back button: it closes the address
                // step and returns from the confirmation to the address.
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: back) {
                        RegenIcon(name: "chevron-right").scaleEffect(x: -1)
                    }
                    .accessibilityLabel(confirming ? "アドレスを編集" : "キャンセル")
                    .disabled(submitting)
                }
            }
        }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                PairingScanner(onFailure: { scanning = false; flow.scannerFailed() }) { value in
                    scanning = false
                    read(.text(value))
                }
                .navigationTitle("QRコードを読み取る")
                .toolbar { Button("キャンセル") { scanning = false } }
            }
        }
    }
#else
    @ViewBuilder private var connection: some View {
        Group {
            if showingHelp {
                HostConnectionHelp { showingHelp = false }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    switch flow.phase {
                    case .entry: addressForm()
                    case .failure(let message): addressForm(error: message)
                    case .reading:
                        ProgressView("ライブラリの情報を読み込み中…").frame(maxWidth: .infinity)
                        HStack { Spacer(); cancelButton }
                    case .confirmation(let address, let info): confirmation(address, info: info, replacing: false)
                    case .replacement(let address, let info): confirmation(address, info: info, replacing: true)
                    case .connecting, .connected:
                        ProgressView("ライブラリに接続中…").frame(maxWidth: .infinity)
                    }
                }
                .frame(width: SetupStep.width, alignment: .leading)
                // The confirmation step draws no Cancel button; Escape still cancels.
                .onExitCommand { if !submitting { cancel() } }
            }
        }
        .font(.system(size: 14))
        .padding(close == nil ? 32 : 0)
        .frame(minHeight: close == nil ? 340 : nil)
        .syncstrTooltips()
    }

    private var cancelButton: some View {
        Button("キャンセル", action: cancel)
            .buttonStyle(OnboardingButton(width: 112, primary: false)).keyboardShortcut(.cancelAction)
    }

    @ViewBuilder private func addressForm(error: String? = nil) -> some View {
        SetupStep.heading("ライブラリに接続", size: 25)
        SetupStep.copy("音楽を管理する端末のアドレスを入力します。")
        VStack(alignment: .leading, spacing: 8) {
            Text("ホストのアドレス").font(.system(size: 13)).foregroundStyle(Studio.fog)
            TextField("ホストのアドレス", text: $address, prompt: Text("music.example.ts.net"))
                .labelsHidden().textFieldStyle(.plain).font(.system(size: 15))
                .padding(.horizontal, 16).frame(height: 40)
                .background(Studio.carbon, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AppearanceColors.separator))
                .focused($editingAddress).task { editingAddress = true }
                .onSubmit { if !trimmedAddress.isEmpty { read(.text(address)) } }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        SetupStep.link("別の端末のライブラリを開く方法") { showingHelp = true }
        SetupStep.link("サンプルライブラリを試す") { read(.text(HostAddress.samples.origin.absoluteString)) }
            .accessibilityIdentifier("open-sample-library")
        HStack(spacing: 8) {
            Spacer()
            cancelButton
            Button("ライブラリを確認") { read(.text(address)) }
                .buttonStyle(OnboardingButton(width: 152)).keyboardShortcut(.defaultAction)
                .disabled(trimmedAddress.isEmpty)
        }.padding(.top, 16)
    }

    @ViewBuilder private func confirmation(_ host: HostAddress, info: HostLibraryInfo, replacing: Bool) -> some View {
        SetupStep.heading(replacing ? "ライブラリを置き換えますか？" : "このライブラリに接続しますか？", size: 22)
        SetupStep.copy(replacing ? "このMacに表示するライブラリを「\(info.name)」に置き換えます。"
                       : "名前とアドレスを確認してください。接続後に曲とプレイリストを読み込みます。")
        HStack(spacing: 16) {
            MacIcon("layers", size: 26).foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(AppearanceColors.action, in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 4) {
                Text(info.name).font(.system(size: 19, weight: .bold))
                Text(host.displayName).font(.system(size: 15)).foregroundStyle(Studio.fog)
            }.lineLimit(2).textSelection(.enabled).syncstrHelp("\(info.name)\n\(host.displayName)")
        }
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 4)
        .background(Studio.carbon, in: RoundedRectangle(cornerRadius: 12))
        HStack(spacing: 8) {
            SetupStep.link("アドレスを編集") { flow.editAddress() }
            Spacer()
            if replacing {
                Button("置き換える", role: .destructive) { confirm(replacing: true) }.controlSize(.large)
            } else {
                Button("接続") { confirm() }.buttonStyle(OnboardingButton(width: 112)).keyboardShortcut(.defaultAction)
            }
        }.padding(.top, 16)
    }
#endif

#if os(iOS)
    private var confirming: Bool {
        switch flow.phase {
        case .confirmation, .replacement: true
        default: false
        }
    }

    private func back() {
        if confirming { flow.editAddress() } else { cancel() }
    }

    private func entry(error: String? = nil) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("ホストに接続").font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text("音楽を管理している端末のQRコードを読み取るか、ホストのアドレスを入力してください。")
                    .font(.callout).foregroundStyle(PhoneStyle.secondary)
                    .padding(.top, 12)
                HStack(spacing: 0) {
                    setupTile("setup-server", size: 42)
                    Spacer()
                    HStack(spacing: 12) {
                        ForEach(0..<3, id: \.self) { _ in Circle().fill(PhoneStyle.signal).frame(width: 6, height: 6) }
                    }
                    Spacer()
                    setupTile("setup-phone", size: 48)
                }
                .frame(width: 246)
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
                .accessibilityHidden(true)
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    Button {
                        Task {
                            if await AVCaptureDevice.requestAccess(for: .video) { scanning = true }
                            else { cameraDenied = true }
                        }
                    } label: {
                        setupButtonLabel("QRコードを読み取る", primary: false)
                    }
                    .padding(.top, 48)
                }
                if cameraDenied || AVCaptureDevice.authorizationStatus(for: .video) == .denied {
                    Text("アドレスを入力するか、設定でカメラへのアクセスを許可してください。")
                        .font(.footnote).foregroundStyle(PhoneStyle.secondary).padding(.top, 8)
                }
                Text("ホストのアドレス").font(.subheadline).padding(.top, 48)
                TextField("ホストのアドレス", text: $address, prompt: Text("music.example.ts.net"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { if !trimmedAddress.isEmpty { read(.text(address)) } }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 54)
                    .background(PhoneStyle.carbon, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.top, 12)
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.red).padding(.top, 8)
                }
                Text("Tailscaleを使う場合は、この\(UIDevice.current.localizedModel)でもTailscaleをオンにしてください。")
                    .font(.footnote).foregroundStyle(PhoneStyle.secondary)
                    .padding(.top, 16)
                // The welcome screen offers the sample too. Kept here for hosts
                // changed later from Settings, which has no other way to it.
                sampleButton.font(.footnote).foregroundStyle(PhoneStyle.signal).padding(.top, 8)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            Button { read(.text(address)) } label: { setupButtonLabel("ライブラリを確認", primary: true) }
                .disabled(trimmedAddress.isEmpty)
                .opacity(trimmedAddress.isEmpty ? 0.5 : 1)
                .padding(.horizontal, 20).padding(.bottom, 8)
                .frame(maxWidth: 440)
                .background(PhoneStyle.graphite)
        }
        .buttonStyle(.plain)
    }

    private func confirmation(_ host: HostAddress, info: HostLibraryInfo, replacing: Bool) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                RegenIcon(name: "circle-check", size: 60).foregroundStyle(PhoneStyle.signal)
                    .frame(width: 100, height: 100)
                    .background(PhoneStyle.carbon, in: Circle())
                    .accessibilityHidden(true)
                    .padding(.top, 72)
                Text(replacing ? "ライブラリを\n置き換えますか？" : "このライブラリに\n接続しますか？")
                    .font(.title.bold()).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 40)
                HStack(spacing: 16) {
                    RegenIcon(name: "layers", size: 26).foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(PhoneStyle.button, in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(info.name).font(.system(size: 19, weight: .bold))
                        Text(host.displayName).font(.subheadline).foregroundStyle(PhoneStyle.secondary)
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 84)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(PhoneStyle.carbon, in: RoundedRectangle(cornerRadius: 18))
                .accessibilityElement(children: .combine)
                .padding(.top, 32)
                Text(replacing ? "この\(UIDevice.current.localizedModel)に表示するライブラリを「\(info.name)」に置き換えます。"
                     : "名前とアドレスを確認してください。\n接続後に曲とプレイリストを読み込みます。")
                    .font(.subheadline).foregroundStyle(PhoneStyle.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 24)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 16) {
                if replacing {
                    Button(role: .destructive) { confirm(replacing: true) } label: {
                        Text("置き換える").font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(.red, in: Capsule())
                    }
                } else {
                    Button { confirm() } label: { setupButtonLabel("接続", primary: true) }
                }
                Button { flow.editAddress() } label: { setupButtonLabel("アドレスを編集", primary: false) }
            }
            .padding(.horizontal, 20).padding(.bottom, 8)
            .frame(maxWidth: 440)
            .background(PhoneStyle.graphite)
        }
        .buttonStyle(.plain)
    }

    private func setupTile(_ image: String, size: CGFloat) -> some View {
        Image(image).renderingMode(.template).resizable().scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(PhoneStyle.signal)
            .frame(width: 88, height: 88)
            .background(PhoneStyle.carbon, in: RoundedRectangle(cornerRadius: 26))
    }

    private func setupButtonLabel(_ title: String, primary: Bool) -> some View {
        Text(title).font(.headline)
            .foregroundStyle(primary ? Color.white : PhoneStyle.signal)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(primary ? PhoneStyle.button : PhoneStyle.carbon, in: Capsule())
            .contentShape(Capsule())
    }
#endif

    private func read(_ input: HostInput) {
        switch input {
        case .link(let url): address = (try? input.address().displayName) ?? url.absoluteString
        case .text(let value): address = value
        }
        reading?.cancel()
        reading = Task { await flow.read(input, using: transfer) }
    }

    private func cancel() {
        reading?.cancel()
        finish()
    }

    private func finish() {
        if let close { close() } else { dismiss() }
    }

    private func confirm(replacing: Bool = false) {
        guard !submitting else { return }
        reading = Task {
            await flow.confirm(using: transfer, replacing: replacing)
            if !Task.isCancelled, case .connected = flow.phase { finish() }
        }
    }
}

struct HostConnectionSettings: View {
    @ObservedObject var library: Library
    let open: (HostSetupRequest) -> Void
    @State private var disconnecting = false
    @State private var message: String?

    private var transfer: LocalTransfer { library.transfer }

    var body: some View {
        if let host = transfer.hostConnection {
            HStack(spacing: 16) {
                Image("regen-layers").resizable().renderingMode(.template).scaledToFit()
                    .frame(width: 26, height: 26)
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(AppearanceColors.action, in: RoundedRectangle(cornerRadius: 13))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(host.name).font(.system(size: 19, weight: .bold))
                    Text(host.address.displayName).font(.system(size: 15)).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
            LabeledContent("曲数") { Text("\(library.tracks.count.formatted())曲") }
            if let refreshed = transfer.hostRefreshedAt {
                LabeledContent("最終更新") { Text(refreshed, format: .relative(presentation: .named)) }
            }
            Button("ライブラリを更新") {
                message = nil
                Task {
                    do { _ = try await transfer.refreshHost() }
                    catch {
                        if !isHostCancellation(error) { message = HostConnectionFlow.message(for: error) }
                    }
                }
            }.disabled(transfer.busy)
            .foregroundStyle(AppearanceColors.accent)
            if transfer.changedHostLibrary != nil {
                Button("ホストの新しいライブラリを確認") {
                    open(HostSetupRequest(input: .text(host.address.origin.absoluteString)))
                }
            }
#if os(macOS)
            HStack {
                Button("ホストを変更…") { open(HostSetupRequest()) }.foregroundStyle(AppearanceColors.accent)
                Spacer()
                disconnectButton("接続を解除…")
            }
#else
            Button("ホストを変更") { open(HostSetupRequest()) }.foregroundStyle(AppearanceColors.accent)
            disconnectButton("接続を解除")
#endif
            if let message { Text(message).font(.callout) }
        } else {
            Button("ホストに接続") { open(HostSetupRequest()) }
        }
    }

    private func disconnectButton(_ title: String) -> some View {
        Button(title, role: .destructive) { disconnecting = true }
            .foregroundStyle(.red)
            .alert("接続を解除しますか？", isPresented: $disconnecting) {
                Button("キャンセル", role: .cancel) {}
                Button("接続を解除", role: .destructive) {
                    Task {
                        do { try await transfer.disconnectHost(); message = nil }
                        catch {
                            if !isHostCancellation(error) { message = "接続を解除できませんでした。" }
                        }
                    }
                }
            } message: { Text("この端末に保存した音楽は、接続を解除した後も再生できます。") }
    }
}
