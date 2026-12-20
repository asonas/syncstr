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
            Form {
                switch flow.phase {
                case .entry: entry
                case .failure(let message):
                    Text(message)
                    entry
                case .reading: ProgressView("ライブラリの情報を読み込み中…")
                case .confirmation(let address, let info):
                    Text("\(address.displayName) のライブラリ「\(info.name)」に接続しますか？")
                    Button("接続") { confirm() }
                    Button("アドレスを編集") { flow.editAddress() }
                case .replacement(let address, let info):
                    Text("この端末に表示するライブラリを、\(address.displayName) の「\(info.name)」に置き換えますか？")
                    Button("置き換える", role: .destructive) { confirm(replacing: true) }
                    Button("アドレスを編集") { flow.editAddress() }
                case .connecting, .connected: ProgressView("ライブラリに接続中…")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("ホストに接続")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { reading?.cancel(); dismiss() }.disabled(submitting)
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
        if showingHelp {
            SetupGuide(sharing: false) { showingHelp = false }
        } else {
            VStack(alignment: .leading, spacing: 32) {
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
            .font(.system(size: 14)).padding(32)
            .frame(width: 496).frame(minHeight: 340)
            .syncstrTooltips()
        }
    }

    private var cancelButton: some View {
        Button("キャンセル") { reading?.cancel(); dismiss() }
            .buttonStyle(OnboardingButton(width: 112, primary: false)).keyboardShortcut(.cancelAction)
    }

    @ViewBuilder private func addressForm(error: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ライブラリに接続").font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text("音楽を管理している端末のアドレスを入力してください。").foregroundStyle(Studio.fog)
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("ホストのアドレス").font(.system(size: 12)).foregroundStyle(Studio.fog)
            TextField("ホストのアドレス", text: $address, prompt: Text("music.example.ts.net"))
                .labelsHidden().textFieldStyle(.roundedBorder).controlSize(.extraLarge)
                .focused($editingAddress).task { editingAddress = true }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 16) {
                Button("別の端末のライブラリを開く方法") { showingHelp = true }
                sampleButton
            }.buttonStyle(.link).foregroundStyle(Studio.signal)
        }
        HStack(spacing: 8) {
            Spacer()
            cancelButton
            Button("ライブラリを確認") { read(.text(address)) }
                .buttonStyle(OnboardingButton(width: 152)).keyboardShortcut(.defaultAction)
                .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder private func confirmation(_ host: HostAddress, info: HostLibraryInfo, replacing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(replacing ? "ライブラリを置き換えますか？" : "「\(info.name)」に接続しますか？")
                .font(.system(size: 20, weight: .semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
            Text(replacing ? "このMacに表示するライブラリを「\(info.name)」に置き換えます。"
                 : "接続すると、このMacで「\(info.name)」の曲を聴けます。")
                .foregroundStyle(Studio.fog).lineLimit(3)
        }
        HStack(spacing: 16) {
            MacIcon("layers", size: 24).foregroundStyle(Studio.signal)
            VStack(alignment: .leading, spacing: 4) {
                Text(info.name).fontWeight(.medium)
                Text(host.displayName).foregroundStyle(Studio.fog)
            }.lineLimit(2).textSelection(.enabled).syncstrHelp("\(info.name)\n\(host.displayName)")
        }
        .padding(16).frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        .background(Studio.carbon, in: RoundedRectangle(cornerRadius: 8))
        HStack(spacing: 8) {
            Button("アドレスを編集") { flow.editAddress() }.buttonStyle(.link).foregroundStyle(Studio.signal)
            Spacer()
            cancelButton
            if replacing {
                Button("置き換える", role: .destructive) { confirm(replacing: true) }.controlSize(.large)
            } else {
                Button("接続") { confirm() }.buttonStyle(OnboardingButton(width: 92)).keyboardShortcut(.defaultAction)
            }
        }
    }
#endif

#if os(iOS)
    @ViewBuilder private var entry: some View {
        Section("ホストのアドレス") {
            TextField("ホストのアドレス", text: $address, prompt: Text("music.example.ts.net"))
                .labelsHidden()
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { read(.text(address)) }
            Button("ライブラリを確認") { read(.text(address)) }.disabled(address.isEmpty)
        }
        Section {
            sampleButton
        } footer: {
            Text("ホストをお持ちでない方は、ason.as のサンプル曲で再生やオフライン保存を試せます。")
        }
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
            Button("QRコードを読み取る") {
                Task {
                    if await AVCaptureDevice.requestAccess(for: .video) { scanning = true }
                    else { cameraDenied = true }
                }
            }
        }
        if cameraDenied || AVCaptureDevice.authorizationStatus(for: .video) == .denied {
            Text("アドレスを入力するか、設定でカメラへのアクセスを許可してください。")
        }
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

    private func confirm(replacing: Bool = false) {
        guard !submitting else { return }
        reading = Task {
            await flow.confirm(using: transfer, replacing: replacing)
            if !Task.isCancelled, case .connected = flow.phase { dismiss() }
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
