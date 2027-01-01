import SwiftUI
import WebKit

struct BandcampRequest: Identifiable {
    enum Section: String, CaseIterable {
        case discover
#if os(macOS)
        case releases
#endif
        case wishlist
#if os(macOS)
        case collection
#endif

        var title: String {
            switch self {
            case .discover: String(localized: "Discover", comment: "Bandcamp section.")
#if os(macOS)
            case .releases: String(localized: "Release Search", comment: "Bandcamp section.")
#endif
            case .wishlist: String(localized: "Wishlist", comment: "Bandcamp section.")
#if os(macOS)
            case .collection: String(localized: "Purchased", comment: "Bandcamp section.")
#endif
            }
        }
    }

    let id = UUID()
    var section: Section = .discover
    var page = BandcampPage.discover
#if os(macOS)
    var artist = ""
#endif
}

struct BandcampView: View {
    @ObservedObject var library: Library
    @StateObject private var browser = BandcampBrowser()
    @State private var section: BandcampRequest.Section
    @State private var importing = false
#if os(macOS)
    @StateObject private var search: BandcampReleaseSearch
#endif
    @AppStorage("bandcamp.wishlist") private var saved = Data()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    private let initialPage: URL

    init(library: Library, request: BandcampRequest) {
        self.library = library
        _section = State(initialValue: request.section)
        initialPage = request.page
#if os(macOS)
        _search = StateObject(wrappedValue: BandcampReleaseSearch(artist: request.artist))
#endif
    }

    private var wishlist: BandcampWishlist { BandcampWishlist(data: saved) }
    private var release: URL? { browser.url.flatMap(BandcampPage.release) }
    private var isSaved: Bool { release.map(wishlist.links.contains) ?? false }

    var body: some View {
        VStack(spacing: 0) {
#if os(macOS)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Text("Bandcamp").font(.headline).fixedSize()
                    Spacer(minLength: 0)
                    sections.fixedSize()
                    Spacer(minLength: 0)
                    close.fixedSize()
                }
                VStack(spacing: 8) {
                    HStack {
                        Text("Bandcamp").font(.headline)
                        Spacer()
                        close
                    }
                    sections
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
#else
            HStack {
                Text("Bandcamp").font(.headline)
                Spacer()
                close
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            sections.padding(.horizontal, 16).padding(.bottom, 8)
#endif
            switch section {
            case .discover:
                discovery
            case .wishlist:
                savedReleases
#if os(macOS)
            case .releases:
                BandcampReleaseSearchView(search: search, library: library) { page in
                    browser.open(page)
                    section = .discover
                }
            case .collection:
                BandcampCollectionView(library: library, importing: $importing)
#endif
            }
        }
#if os(macOS)
        .frame(minWidth: 600, idealWidth: 960, maxWidth: .infinity, minHeight: 480, idealHeight: 660, maxHeight: .infinity)
        .presentationSizing(.fitted)
#else
        .presentationDetents([.large])
#endif
        .background(AppearanceColors.content)
        .interactiveDismissDisabled(importing)
        .alert("Open in Browser?", isPresented: Binding(
            get: { browser.external != nil }, set: { if !$0 { browser.external = nil } }
        ), presenting: browser.external) { page in
            Button("Open") { openURL(page) }
            Button("Cancel", role: .cancel) {}
        } message: { page in
            Text(page.host ?? "")
        }
    }

    private var sections: some View {
        Picker("Bandcamp", selection: $section) {
            ForEach(BandcampRequest.Section.allCases, id: \.self) { item in
                Text(item.title).tag(item)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(importing)
    }

    private var close: some View {
        Button { dismiss() } label: {
            Text("Close")
#if os(iOS)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
#endif
        }
            .keyboardShortcut(.cancelAction)
            .disabled(importing)
            .accessibilityIdentifier("bandcamp-close")
    }

    private var discovery: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Button("Back", systemImage: "chevron.left") { browser.webView.goBack() }
                    .disabled(!browser.canGoBack)
                    .help("Back")
                Button("Open Discover", systemImage: "house") { browser.open(BandcampPage.discover) }
                    .help("Open Discover")
                Button("Reload", systemImage: "arrow.clockwise", action: browser.reload)
                    .help("Reload")
                if browser.loading {
                    ProgressView().controlSize(.small).padding(.horizontal, 4)
                }
                Spacer(minLength: 0)
                if let release {
                    let label = isSaved ? String(localized: "Remove from Wishlist") : String(localized: "Add to Wishlist")
                    Button(label, systemImage: isSaved ? "bookmark.fill" : "bookmark") { toggle(release) }
                        .help(label)
                        .accessibilityIdentifier("bandcamp-wishlist-toggle")
                }
                if let page = browser.url, BandcampPage.canBrowse(page) {
                    Button("Open in Browser", systemImage: "safari") { openURL(page) }
                        .help("Open in Browser")
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(BandcampIconButtonStyle())
            .padding(.horizontal, 8)
#if os(macOS)
            .frame(minHeight: 40)
#else
            .frame(minHeight: 48)
            // Larger icons would overlap in their fixed 44-point targets.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
#endif
            Divider()
            if browser.failed {
                ContentUnavailableView {
                    Label("Couldn't Open Bandcamp", systemImage: "network.slash")
                } actions: {
                    Button("Try Again", action: browser.reload)
                }
            } else {
                BandcampWebView(webView: browser.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if library.canResumeAfterPreview, let track = library.current {
                Divider()
                HStack(spacing: 16) {
                    Text(track.title).lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Resume Original Song") { library.resumePlayback() }
                        .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
        .onAppear {
            browser.attach(to: library)
            browser.openIfNeeded(initialPage)
        }
        .onDisappear { browser.detach() }
        .task(id: library.hasPlaybackIntent) {
            if library.hasPlaybackIntent { await browser.watchPlayback() }
        }
        .onChange(of: library.playing) { _, playing in
            if playing { browser.pausePreview() }
        }
    }

    @ViewBuilder private var savedReleases: some View {
        if wishlist.links.isEmpty {
            ContentUnavailableView {
                Label("Your Wishlist Is Empty", systemImage: "bookmark")
            } description: {
                Text("Tap the bookmark on an album or song page to save its link on this device.")
            } actions: {
                Button("Find Releases") { section = .discover }
            }
            // Fill the sheet, so the section bar stays at its top.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(wishlist.links, id: \.self) { page in
                HStack(spacing: 16) {
                    Button {
                        browser.open(page)
                        section = .discover
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(page.lastPathComponent.replacingOccurrences(of: "-", with: " "))
                                .font(.headline)
                            Text(page.host ?? "").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button("Remove from Wishlist", systemImage: "bookmark.fill") { toggle(page) }
                        .labelStyle(.iconOnly).buttonStyle(BandcampIconButtonStyle())
                        .help("Remove from Wishlist")
                }
                .padding(.vertical, 8)
            }
        }
    }

    private func toggle(_ page: URL) {
        if let data = try? wishlist.toggling(page) { saved = data }
    }
}

private struct BandcampIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
#if os(macOS)
            .frame(width: 32, height: 32)
#else
            .frame(width: 44, height: 44)
#endif
            .contentShape(Rectangle())
            .foregroundStyle(.tint)
            .opacity(isEnabled ? (configuration.isPressed ? 0.5 : 1) : 0.3)
    }
}

#if os(macOS)
private struct BandcampWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#else
private struct BandcampWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#endif
