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
        Button("Try the Sample Library") {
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
    // Phone landscape has too little height for the decoration above the content.
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    private var short: Bool { verticalSizeClass == .compact }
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
                    ProgressView("Reading library information…").frame(maxWidth: .infinity, maxHeight: .infinity)
                case .confirmation(let address, let info): confirmation(address, info: info, replacing: false)
                case .replacement(let address, let info): confirmation(address, info: info, replacing: true)
                case .connecting, .connected:
                    ProgressView("Connecting to library…").frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    .accessibilityLabel(confirming ? String(localized: "Edit Address") : String(localized: "Cancel"))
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
                .navigationTitle("Scan QR Code")
                .toolbar { Button("Cancel") { scanning = false } }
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
                        ProgressView("Reading library information…").frame(maxWidth: .infinity)
                        HStack { Spacer(); cancelButton }
                    case .confirmation(let address, let info): confirmation(address, info: info, replacing: false)
                    case .replacement(let address, let info): confirmation(address, info: info, replacing: true)
                    case .connecting, .connected:
                        ProgressView("Connecting to library…").frame(maxWidth: .infinity)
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
        Button("Cancel", action: cancel)
            .buttonStyle(OnboardingButton(width: 112, primary: false)).keyboardShortcut(.cancelAction)
    }

    @ViewBuilder private func addressForm(error: String? = nil) -> some View {
        SetupStep.heading("Connect to Library", size: 25)
        SetupStep.copy("Enter the address of the device that manages your music.")
        VStack(alignment: .leading, spacing: 8) {
            Text("Host Address").font(.system(size: 13)).foregroundStyle(Studio.fog)
            TextField("Host Address", text: $address, prompt: Text(verbatim: "music.example.ts.net"))
                .labelsHidden().textFieldStyle(.plain).font(.system(size: 15))
                .padding(.horizontal, 16).frame(height: 40)
                .background(Studio.carbon, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AppearanceColors.separator))
                .focused($editingAddress).task { editingAddress = true }
                .onSubmit { if !trimmedAddress.isEmpty { read(.text(address)) } }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
        SetupStep.link("How to Open a Library on Another Device") { showingHelp = true }
        SetupStep.link("Try the Sample Library") { read(.text(HostAddress.samples.origin.absoluteString)) }
            .accessibilityIdentifier("open-sample-library")
        HStack(spacing: 8) {
            Spacer()
            cancelButton
            Button("Check Library") { read(.text(address)) }
                .buttonStyle(OnboardingButton(width: 152)).keyboardShortcut(.defaultAction)
                .disabled(trimmedAddress.isEmpty)
        }.padding(.top, 16)
    }

    @ViewBuilder private func confirmation(_ host: HostAddress, info: HostLibraryInfo, replacing: Bool) -> some View {
        SetupStep.heading(replacing ? "Replace Library?" : "Connect to This Library?", size: 22)
        SetupStep.copy(replacing ? "This replaces the library shown on this Mac with \"\(info.name)\"."
                       : "Check the name and address. Tracks and playlists load after you connect.")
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
            SetupStep.link("Edit Address") { flow.editAddress() }
            Spacer()
            if replacing {
                Button("Replace", role: .destructive) { confirm(replacing: true) }.controlSize(.large)
            } else {
                Button("Connect") { confirm() }.buttonStyle(OnboardingButton(width: 112)).keyboardShortcut(.defaultAction)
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
        ScrollViewReader { proxy in
            entryForm(error: error)
                // Each failure shows a new form, so this runs once per failure.
                .task(id: error) { if error != nil { proxy.scrollTo("host-error", anchor: .bottom) } }
        }
    }

    private func entryForm(error: String?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Connect to Host").font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text("Scan the QR code of the device that manages your music, or enter the host address.")
                    .font(.callout).foregroundStyle(PhoneStyle.secondary)
                    .padding(.top, 12)
                if !short {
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
                }
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    Button {
                        Task {
                            if await AVCaptureDevice.requestAccess(for: .video) { scanning = true }
                            else { cameraDenied = true }
                        }
                    } label: {
                        setupButtonLabel("Scan QR Code", primary: false)
                    }
                    .padding(.top, short ? 20 : 48)
                }
                if cameraDenied || AVCaptureDevice.authorizationStatus(for: .video) == .denied {
                    Text("Enter the address, or allow camera access in Settings.")
                        .font(.footnote).foregroundStyle(PhoneStyle.secondary).padding(.top, 8)
                }
                Text("Host Address").font(.subheadline).padding(.top, short ? 20 : 48)
                TextField("Host Address", text: $address, prompt: Text(verbatim: "music.example.ts.net"))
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
                    Text(error).font(.footnote).foregroundStyle(.red).padding(.top, 8).id("host-error")
                }
                Text("If you use Tailscale, turn it on for this \(UIDevice.current.localizedModel) too.")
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
            Button { read(.text(address)) } label: { setupButtonLabel("Check Library", primary: true) }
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
                if !short {
                    RegenIcon(name: "circle-check", size: 60).foregroundStyle(PhoneStyle.signal)
                        .frame(width: 100, height: 100)
                        .background(PhoneStyle.carbon, in: Circle())
                        .accessibilityHidden(true)
                        .padding(.top, 72)
                }
                (replacing ? Text("Replace\nLibrary?") : Text("Connect to\nThis Library?"))
                    .font(.title.bold()).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, short ? 0 : 40)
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
                .padding(.top, short ? 16 : 32)
                (replacing ? Text("This replaces the library shown on this \(UIDevice.current.localizedModel) with \"\(info.name)\".")
                     : Text("Check the name and address.\nTracks and playlists load after you connect."))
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
            let layout = short ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 16))
            layout {
                if replacing {
                    Button(role: .destructive) { confirm(replacing: true) } label: {
                        Text("Replace").font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(.red, in: Capsule())
                    }
                } else {
                    Button { confirm() } label: { setupButtonLabel("Connect", primary: true) }
                }
                Button { flow.editAddress() } label: { setupButtonLabel("Edit Address", primary: false) }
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

    private func setupButtonLabel(_ title: LocalizedStringKey, primary: Bool) -> some View {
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
            LabeledContent("Tracks") { Text(library.tracks.count, format: .number) }
            if let refreshed = transfer.hostRefreshedAt {
                LabeledContent("Last Refreshed") { Text(refreshed, format: .relative(presentation: .named)) }
            }
            Button("Refresh Library") {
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
                Button("Check the Host's New Library") {
                    open(HostSetupRequest(input: .text(host.address.origin.absoluteString)))
                }
            }
#if os(macOS)
            HStack {
                Button("Change Host…") { open(HostSetupRequest()) }.foregroundStyle(AppearanceColors.accent)
                Spacer()
                disconnectButton("Disconnect from Host…")
            }
#else
            Button("Change Host") { open(HostSetupRequest()) }.foregroundStyle(AppearanceColors.accent)
            disconnectButton("Disconnect")
#endif
            if let message { Text(message).font(.callout) }
        } else {
            Button("Connect to Host") { open(HostSetupRequest()) }
        }
    }

    private func disconnectButton(_ title: LocalizedStringKey) -> some View {
        Button(title, role: .destructive) { disconnecting = true }
            .foregroundStyle(.red)
            .alert("Disconnect from This Host?", isPresented: $disconnecting) {
                Button("Cancel", role: .cancel) {}
                Button("Disconnect", role: .destructive) {
                    Task {
                        do { try await transfer.disconnectHost(); message = nil }
                        catch {
                            if !isHostCancellation(error) { message = String(localized: "Couldn't disconnect from the host.") }
                        }
                    }
                }
            } message: { Text("Music saved on this device stays playable after you disconnect.") }
    }
}
