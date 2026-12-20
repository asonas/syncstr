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
        Button("Try the Sample Library") {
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
                case .reading: ProgressView("Reading library information…")
                case .confirmation(let address, let info):
                    Text("Connect to the library \"\(info.name)\" at \(address.displayName)?")
                    Button("Connect") { confirm() }
                    Button("Edit Address") { flow.editAddress() }
                case .replacement(let address, let info):
                    Text("Replace the library shown on this device with \"\(info.name)\" at \(address.displayName)?")
                    Button("Replace", role: .destructive) { confirm(replacing: true) }
                    Button("Edit Address") { flow.editAddress() }
                case .connecting, .connected: ProgressView("Connecting to library…")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Connect to Host")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { reading?.cancel(); dismiss() }.disabled(submitting)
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
        if showingHelp {
            SetupGuide(sharing: false) { showingHelp = false }
        } else {
            VStack(alignment: .leading, spacing: 32) {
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
            .font(.system(size: 14)).padding(32)
            .frame(width: 496).frame(minHeight: 340)
            .syncstrTooltips()
        }
    }

    private var cancelButton: some View {
        Button("Cancel") { reading?.cancel(); dismiss() }
            .buttonStyle(OnboardingButton(width: 112, primary: false)).keyboardShortcut(.cancelAction)
    }

    @ViewBuilder private func addressForm(error: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Connect to Library").font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Text("Enter the address of the device that manages your music.").foregroundStyle(Studio.fog)
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("Host Address").font(.system(size: 12)).foregroundStyle(Studio.fog)
            TextField("Host Address", text: $address, prompt: Text(verbatim: "music.example.ts.net"))
                .labelsHidden().textFieldStyle(.roundedBorder).controlSize(.extraLarge)
                .focused($editingAddress).task { editingAddress = true }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 16) {
                Button("How to Open a Library on Another Device") { showingHelp = true }
                sampleButton
            }.buttonStyle(.link).foregroundStyle(Studio.signal)
        }
        HStack(spacing: 8) {
            Spacer()
            cancelButton
            Button("Check Library") { read(.text(address)) }
                .buttonStyle(OnboardingButton(width: 152)).keyboardShortcut(.defaultAction)
                .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder private func confirmation(_ host: HostAddress, info: HostLibraryInfo, replacing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            (replacing ? Text("Replace Library?") : Text("Connect to \"\(info.name)\"?"))
                .font(.system(size: 20, weight: .semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
            (replacing ? Text("This replaces the library shown on this Mac with \"\(info.name)\".")
                 : Text("Once connected, you can listen to the tracks in \"\(info.name)\" on this Mac."))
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
            Button("Edit Address") { flow.editAddress() }.buttonStyle(.link).foregroundStyle(Studio.signal)
            Spacer()
            cancelButton
            if replacing {
                Button("Replace", role: .destructive) { confirm(replacing: true) }.controlSize(.large)
            } else {
                Button("Connect") { confirm() }.buttonStyle(OnboardingButton(width: 92)).keyboardShortcut(.defaultAction)
            }
        }
    }
#endif

#if os(iOS)
    @ViewBuilder private var entry: some View {
        Section("Host Address") {
            TextField("Host Address", text: $address, prompt: Text(verbatim: "music.example.ts.net"))
                .labelsHidden()
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit { read(.text(address)) }
            Button("Check Library") { read(.text(address)) }.disabled(address.isEmpty)
        }
        Section {
            sampleButton
        } footer: {
            Text("If you don't have a host, you can try playback and offline saving with the sample tracks from ason.as.")
        }
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
            Button("Scan QR Code") {
                Task {
                    if await AVCaptureDevice.requestAccess(for: .video) { scanning = true }
                    else { cameraDenied = true }
                }
            }
        }
        if cameraDenied || AVCaptureDevice.authorizationStatus(for: .video) == .denied {
            Text("Enter the address, or allow camera access in Settings.")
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
            VStack(alignment: .leading, spacing: 2) {
                Text(host.name)
                Text(host.address.displayName).font(.callout).foregroundStyle(.secondary)
            }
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
            if transfer.changedHostLibrary != nil {
                Button("Check the Host's New Library") {
                    open(HostSetupRequest(input: .text(host.address.origin.absoluteString)))
                }
            }
            Button("Change Host") { open(HostSetupRequest()) }
            Button("Disconnect", role: .destructive) { disconnecting = true }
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
            if let message { Text(message).font(.callout) }
        } else {
            Button("Connect to Host") { open(HostSetupRequest()) }
        }
    }
}
