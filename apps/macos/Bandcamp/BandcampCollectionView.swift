#if DEBUG && os(macOS)
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class BandcampCollection: ObservableObject {
    @Published private(set) var albums: [BandcampAlbum] = []
    @Published private(set) var client: BandcampClient?
    @Published private(set) var hasMore = false
    @Published private(set) var savedLogin = false
    @Published private(set) var revision: UUID?
    @Published var progress: String?
    @Published var message: String?
    @Published var imported: [String: Int] = [:]
    private var user = ""
    private var keys: [String: String] = [:]
    private var offset = 0
    private(set) var task: Task<Void, Never>?
    private let loginStore: any BandcampLoginStore
    private let makeClient: (BandcampCredentials) -> BandcampClient

    init(loginStore: any BandcampLoginStore = BandcampKeychain.shared,
         makeClient: @escaping (BandcampCredentials) -> BandcampClient = { BandcampClient($0) }) {
        self.loginStore = loginStore
        self.makeClient = makeClient
    }

    func key(_ album: BandcampAlbum) -> String {
        keys[album.id] ?? BandcampRecord.key(username: user, album: album.id)
    }

    func isImported(_ album: BandcampAlbum) -> Bool {
        guard let count = imported[key(album)] else { return false }
        return album.songCount == nil || album.songCount == count
    }

    func perform(_ label: String, operation: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { return }
        progress = label
        message = nil
        task = Task {
            defer { progress = nil; task = nil }
            do {
                try Task.checkCancellation()
                try await operation()
            } catch is CancellationError {
                message = nil
            } catch {
                message = (error as? BandcampError ?? .cannotWrite).localizedDescription
            }
        }
    }

    func cancel() { task?.cancel() }

    func restore() {
        perform(String(localized: "Checking connection…")) { [self] in
            guard let credentials = try await loginStore.load() else { return }
            savedLogin = true
            try Task.checkCancellation()
            try await connect(credentials, remember: false)
        }
    }

    func connect(_ credentials: BandcampCredentials, remember: Bool) async throws {
        let newClient = makeClient(credentials)
        // Bandcamp's ping is public. Require a successful private collection read.
        let first = try await newClient.albums()
        try Task.checkCancellation()
        if remember { try await loginStore.save(credentials) }
        savedLogin = true
        user = credentials.username
        client = newClient
        applyPage(first, reset: true)
    }

    func fetch(reset: Bool) {
        guard let client else { restore(); return }
        perform(String(localized: "Getting purchased releases…")) { [self] in
            let page = try await client.albums(offset: reset ? 0 : offset)
            try Task.checkCancellation()
            applyPage(page, reset: reset)
        }
    }

    func applyPage(_ page: [BandcampAlbum], reset: Bool) {
        var seen = reset ? Set<String>() : Set(albums.map(\.id))
        let additions = page.filter { seen.insert($0.id).inserted }
        if reset {
            revision = UUID()
            keys.removeAll()
        }
        for album in additions { keys[album.id] = BandcampRecord.key(username: user, album: album.id) }
        offset = (reset ? 0 : offset) + page.count
        hasMore = !additions.isEmpty && page.count >= BandcampClient.pageSize
        albums = reset ? additions : albums + additions
    }

    func disconnect() {
        perform(String(localized: "Disconnecting…")) { [self] in
            try await loginStore.remove()
            user = ""
            revision = nil
            keys.removeAll()
            client = nil
            savedLogin = false
            albums = []
            imported = [:]
            offset = 0
            hasMore = false
        }
    }
}

struct BandcampCollectionView: View {
    private struct Verification: Equatable {
        let folder: ObjectIdentifier?
        let revision: UUID?
    }

    @ObservedObject var library: Library
    @Binding var importing: Bool
    @StateObject private var collection = BandcampCollection()
    @State private var username = ""
    @State private var password = ""
    @State private var onlyMissing = false
    @State private var confirmingDisconnect = false
    @State private var checkingFiles = false
    @State private var canCancel = true

    private var busy: Bool { collection.progress != nil }
    private var exportsOnly: Bool {
        library.musicFolder == nil && (library.connected || library.transfer.hostConnection != nil || library.transfer.retainsHostCatalog)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                Button("Import from ZIP or Folder…") { chooseSource() }
                    .accessibilityIdentifier("bandcamp-import-files")
                Spacer()
                if collection.savedLogin {
                    Button("Refresh") { collection.fetch(reset: true) }
                    Button("Disconnect…") { confirmingDisconnect = true }
                }
            }
            .disabled(busy)
            if exportsOnly {
                Text("Items are saved to a folder on this Mac. They aren't added to the connected host.")
                    .foregroundStyle(.secondary)
            } else if let folder = library.musicFolder {
                Text("Choosing the music folder \"\(folder.name)\" as the destination adds the items to the library.")
                    .foregroundStyle(.secondary)
            } else {
                Text("The folder you choose as the destination opens as the library.").foregroundStyle(.secondary)
            }
            Divider()
            if let client = collection.client {
                albums(client).disabled(busy)
            } else {
                signIn.disabled(busy)
            }
            if let progress = collection.progress {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(progress)
                    Spacer()
                    if canCancel { Button("Cancel") { collection.cancel() } }
                }
            } else if let message = collection.message {
                Text(message).textSelection(.enabled)
            }
        }
        .padding(20)
        .onAppear { collection.restore() }
        .onDisappear { collection.cancel(); password = "" }
        .task(id: Verification(folder: library.musicFolder.map { ObjectIdentifier($0.access) }, revision: collection.revision)) {
            collection.imported = [:]
            checkingFiles = false
            guard let folder = library.musicFolder, collection.client != nil else { return }
            checkingFiles = true
            defer { if !Task.isCancelled { checkingFiles = false } }
            if let ids = try? await BandcampRecord.verifiedAlbums(in: folder), !Task.isCancelled {
                collection.imported = ids
            }
        }
        .confirmationDialog("Disconnect Bandcamp?", isPresented: $confirmingDisconnect) {
            Button("Disconnect Account", role: .destructive) { collection.disconnect() }
        } message: {
            Text("This removes the connection details from this Mac's keychain. Imported audio remains.")
        }
    }

    private var signIn: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Get Purchased Releases").font(.title2.bold())
            Text("Enter the Subsonic-only details issued in Bandcamp Fan Settings. Your regular login password isn't used.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Link("Open Fan Settings in Browser", destination: BandcampPage.fanSettings)
            TextField("Subsonic Username", text: $username)
                .accessibilityIdentifier("bandcamp-user")
            SecureField("Subsonic Password", text: $password)
                .accessibilityIdentifier("bandcamp-password")
            HStack(spacing: 16) {
                Text("After connecting, the details are saved in this Mac's keychain.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Connect") {
                    let credentials = BandcampCredentials(username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                                                          password: password)
                    collection.perform(String(localized: "Connecting…")) {
                        try await collection.connect(credentials, remember: true)
                        username = ""
                        password = ""
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            }
        }
        .controlSize(.large)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func albums(_ client: BandcampClient) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                Toggle("Not Imported Only", isOn: $onlyMissing).disabled(checkingFiles || exportsOnly)
                if checkingFiles { Text("Checking saved audio…").foregroundStyle(.secondary) }
            }
            Text("Import saves the audio in the format delivered by Subsonic. To use FLAC or ALAC, choose the ZIP you downloaded from the purchase page in the release's menu.")
                .font(.callout).foregroundStyle(.secondary)
            List {
                let visible = collection.albums.filter { !onlyMissing || !collection.isImported($0) }
                if visible.isEmpty {
                    Text(collection.albums.isEmpty ? String(localized: "No purchased releases.") : String(localized: "No releases in this list are waiting to be imported."))
                        .foregroundStyle(.secondary)
                }
                ForEach(visible) { album in
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(album.name).font(.headline)
                            Text([album.artist, album.songCount.map { String(localized: "\($0) tracks") }].compactMap { $0 }.joined(separator: " · "))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if collection.isImported(album) {
                            Text("Imported").foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 8) {
                                Button(exportsOnly ? String(localized: "Save to Mac…") : String(localized: "Import…")) {
                                    chooseDestination(for: .purchased(album, client: client, key: collection.key(album)))
                                }
                                Menu {
                                    Button("Choose ZIP or Folder for This Release…") { chooseSource(for: album) }
                                } label: {
                                    Label("Import in Another Format", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .help("Choose ZIP or Folder for This Release")
                            }
                            .disabled(checkingFiles)
                        }
                    }.padding(.vertical, 8)
                }
                if collection.hasMore { Button("Load More") { collection.fetch(reset: false) } }
            }
            .listStyle(.plain)
        }
    }

    private func chooseSource(for album: BandcampAlbum? = nil) {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.folder, .zip, .audio]
        panel.prompt = String(localized: "Choose", comment: "Open panel confirmation button.")
        if let album { panel.message = String(localized: "Choose the audio for \"\(album.name)\". The song count, release title, and song titles are checked.") }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            // AppKit has not necessarily restored keyWindow while dismissing the source panel.
            DispatchQueue.main.async {
                if let album, let client = collection.client {
                    chooseDestination(for: .purchased(album, client: client, key: collection.key(album), files: url), in: window)
                } else {
                    chooseDestination(for: .local(url), in: window)
                }
            }
        }
    }

    private func chooseDestination(for source: BandcampImport.Source, in parent: NSWindow? = nil) {
        guard let window = parent ?? NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        let original = library.musicFolder?.access
        let export = exportsOnly
        panel.directoryURL = original?.url ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
        panel.prompt = export ? String(localized: "Save", comment: "Short button title.") : String(localized: "Import", comment: "Open panel confirmation button.")
        panel.message = original.map { String(localized: "Allow writing to \"\($0.url.lastPathComponent)\".") }
            ?? (export ? String(localized: "Choose where to save on this Mac.") : String(localized: "The folder you choose as the destination opens as the library."))
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let root = panel.url else { return }
            if let original, original.url.standardizedFileURL.path != root.standardizedFileURL.path {
                collection.message = String(localized: "Choose the music folder \"\(original.url.lastPathComponent)\" that is open in the library.")
                return
            }
            collection.perform(String(localized: "Preparing import…")) {
                importing = true
                defer { importing = false; canCancel = true }
                let sourceAccess = source.selectedFiles.map(MusicFolderAccess.init)
                let destinationAccess = MusicFolderAccess(root)
                defer { withExtendedLifetime((sourceAccess, destinationAccess)) {} }
                let result = try await BandcampImport.run(source, to: root) { collection.progress = $0 }
                canCancel = false
                let summary = String(localized: "\(result.names.count) tracks (\(result.audioDetails.joined(separator: String(localized: ", ", comment: "Separator between audio detail items."))))")
                if export {
                    collection.message = String(localized: "Saved \(summary) to \"\(result.directory.lastPathComponent)\".")
                } else {
                    collection.progress = String(localized: "Updating library…")
                    guard let folder = await library.refreshImportedFolder(root, original: original),
                          result.isRegistered(in: folder) else { throw BandcampError.savedOnly }
                    collection.message = String(localized: "Added \(summary) to the library.")
                }
            }
        }
    }
}
#endif
