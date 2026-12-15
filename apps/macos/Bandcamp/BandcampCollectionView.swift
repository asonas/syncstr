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
        perform("接続を確認中…") { [self] in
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
        perform("購入済みの作品を取得中…") { [self] in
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
        perform("連携を解除中…") { [self] in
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
                Button("ZIP・フォルダから取り込む…") { chooseSource() }
                    .accessibilityIdentifier("bandcamp-import-files")
                Spacer()
                if collection.savedLogin {
                    Button("更新") { collection.fetch(reset: true) }
                    Button("連携を解除…") { confirmingDisconnect = true }
                }
            }
            .disabled(busy)
            if exportsOnly {
                Text("保存先はこのMacのフォルダです。接続中のホストには追加されません。")
                    .foregroundStyle(.secondary)
            } else if let folder = library.musicFolder {
                Text("保存先に音楽フォルダ「\(folder.name)」を指定すると、ライブラリに追加されます。")
                    .foregroundStyle(.secondary)
            } else {
                Text("保存先に選んだフォルダをライブラリとして開きます。").foregroundStyle(.secondary)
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
                    if canCancel { Button("キャンセル") { collection.cancel() } }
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
        .confirmationDialog("Bandcampの連携を解除しますか？", isPresented: $confirmingDisconnect) {
            Button("連携を解除", role: .destructive) { collection.disconnect() }
        } message: {
            Text("このMacのキーチェーンから接続情報を削除します。取り込んだ音源は残ります。")
        }
    }

    private var signIn: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("購入済みの作品を取得").font(.title2.bold())
            Text("BandcampのFan Settingsで発行したSubsonic専用の情報を入力してください。通常のログインパスワードは使いません。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Link("Fan Settingsをブラウザで開く", destination: BandcampPage.fanSettings)
            TextField("Subsonicユーザー名", text: $username)
                .accessibilityIdentifier("bandcamp-user")
            SecureField("Subsonicパスワード", text: $password)
                .accessibilityIdentifier("bandcamp-password")
            HStack(spacing: 16) {
                Text("接続後、このMacのキーチェーンに保存します。")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("接続") {
                    let credentials = BandcampCredentials(username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                                                          password: password)
                    collection.perform("接続中…") {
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
                Toggle("未取り込みのみ", isOn: $onlyMissing).disabled(checkingFiles || exportsOnly)
                if checkingFiles { Text("保存済みの音源を確認中…").foregroundStyle(.secondary) }
            }
            Text("「取り込む」ではSubsonicから届いた形式で保存します。FLACやALACを指定する場合は、作品のメニューから購入ページで取得したZIPを選んでください。")
                .font(.callout).foregroundStyle(.secondary)
            List {
                let visible = collection.albums.filter { !onlyMissing || !collection.isImported($0) }
                if visible.isEmpty {
                    Text(collection.albums.isEmpty ? "購入済みの作品がありません。" : "この一覧に未取り込みの作品はありません。")
                        .foregroundStyle(.secondary)
                }
                ForEach(visible) { album in
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(album.name).font(.headline)
                            Text([album.artist, album.songCount.map { "\($0)曲" }].compactMap { $0 }.joined(separator: " · "))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if collection.isImported(album) {
                            Text("取り込み済み").foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 8) {
                                Button(exportsOnly ? "Macに保存…" : "取り込む…") {
                                    chooseDestination(for: .purchased(album, client: client, key: collection.key(album)))
                                }
                                Menu {
                                    Button("この作品のZIP・フォルダを選ぶ…") { chooseSource(for: album) }
                                } label: {
                                    Label("別の形式で取り込む", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .help("この作品のZIP・フォルダを選ぶ")
                            }
                            .disabled(checkingFiles)
                        }
                    }.padding(.vertical, 8)
                }
                if collection.hasMore { Button("さらに読み込む") { collection.fetch(reset: false) } }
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
        panel.prompt = "選択"
        if let album { panel.message = "「\(album.name)」の音源を選んでください。曲数、作品名、曲名を照合します。" }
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
        panel.prompt = export ? "保存" : "取り込む"
        panel.message = original.map { "「\($0.url.lastPathComponent)」への書き込みを許可してください。" }
            ?? (export ? "このMacでの保存先を選んでください。" : "保存先に選んだフォルダをライブラリとして開きます。")
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let root = panel.url else { return }
            if let original, original.url.standardizedFileURL.path != root.standardizedFileURL.path {
                collection.message = "ライブラリで開いている音楽フォルダ「\(original.url.lastPathComponent)」を選んでください。"
                return
            }
            collection.perform("取り込みを準備中…") {
                importing = true
                defer { importing = false; canCancel = true }
                let sourceAccess = source.selectedFiles.map(MusicFolderAccess.init)
                let destinationAccess = MusicFolderAccess(root)
                defer { withExtendedLifetime((sourceAccess, destinationAccess)) {} }
                let result = try await BandcampImport.run(source, to: root) { collection.progress = $0 }
                canCancel = false
                let summary = "\(result.names.count)曲（\(result.audioDetails.joined(separator: "、"))）"
                if export {
                    collection.message = "\(summary)を「\(result.directory.lastPathComponent)」に保存しました。"
                } else {
                    collection.progress = "ライブラリを更新中…"
                    guard let folder = await library.refreshImportedFolder(root, original: original),
                          result.isRegistered(in: folder) else { throw BandcampError.savedOnly }
                    collection.message = "\(summary)をライブラリに追加しました。"
                }
            }
        }
    }
}
#endif
