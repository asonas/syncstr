import AppKit
import SwiftUI
import XCTest

@MainActor
final class SaveStateAccessibilityTests: XCTestCase {
    func testNarrowArtistPageExposesEachSongsSaveStateAsAnIcon() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        removeStoreAfterTest(root)
        let store = LocalMusicStore(root: root)
        let library = makeLibrary(localStore: store)
        let entries = (1...4).map { number in
            LocalEntry(track: Track(id: "track-\(number)", title: "Song \(number)", artist: "Fixture Artist",
                                    album: "Fixture Album", track: number, suffix: "wav", size: 1024),
                       sha256: LocalMusicStore.digest(Data(repeating: UInt8(number), count: 1024)), artwork: nil)
        }
        try saveHostFixture(entries, in: store)
        // Like a disconnected device, so opening the page contacts no host.
        _ = try store.database().forgetHost()
        try Data(repeating: 1, count: 1024).write(to: store.fileURL(entries[0]))
        try store.database().saveAudioPin(entries[0])
        await library.restoreLibrary()
        await library.inventoryTask?.value
        let catalog = try XCTUnwrap(library.localCatalog)
        library.transfer.saveRequests = [
            OfflineSaveRequest(id: "track:track-2", library: catalog.id, entries: [entries[1]], state: .failed,
                               trackFailures: ["track-2": "Fixture failure"]),
            OfflineSaveRequest(id: "track:track-3", library: catalog.id, entries: [entries[2]], state: .waiting)
        ]
        let windowID = UUID()
        let navigationID = try XCTUnwrap(library.navigationID)
        let defaults = UserDefaults.standard
        let pageKey = SavedLibraryPage<BrowserPage>.key(navigationID)
        defer {
            defaults.removeObject(forKey: windowID.uuidString)
            defaults.removeObject(forKey: pageKey)
        }
        let page = BrowserPage(destination: .artists, selectedArtist: "Fixture Artist")
        defaults.set(SavedLibraryPage(libraryID: navigationID, page: page).save(active: false), forKey: windowID.uuidString)
        // SwiftUI exposes the tree only after an assistive app announces itself.
        let enhancedUI = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApplication.shared.accessibilitySetValue(true, forAttribute: enhancedUI)
        defer { NSApplication.shared.accessibilitySetValue(false, forAttribute: enhancedUI) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 1150),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        let host = NSHostingView(rootView: LibraryView(library: library, windowID: windowID).modifier(AppAppearance()))
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(NSSize(width: 640, height: 1150))
        defer {
            window.contentView = nil
            window.close()
        }
        var tree: [Element] = []
        try await waitFor {
            host.layoutSubtreeIfNeeded()
            tree = walk(host)
            return hasSongRows(tree)
        }
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(host.bounds.width, 640)
        let expected = [
            [Element(role: "AXImage", label: "Saved")],
            [Element(role: "AXImage", label: "Save Failed")],
            [Element(role: "AXImage", label: "Waiting for Connection")], []
        ]
        for number in 1...4 {
            let start = try XCTUnwrap(tree.firstIndex { $0.role == "AXButton" && $0.label.hasPrefix("Song \(number), ") },
                                     "Missing Song \(number) row button")
            let end = try XCTUnwrap(tree.indices.dropFirst(start + 1).first { tree[$0].role == "AXMenuButton" },
                                   "Missing Song \(number) More Actions button")
            XCTAssertEqual(Array(tree[(start + 1)..<end]), expected[number - 1], "Save state for Song \(number)")
        }
    }

    private struct Element: Equatable {
        let role: String
        let label: String
    }

    private func hasSongRows(_ tree: [Element]) -> Bool {
        (1...4).allSatisfy { number in
            tree.contains { $0.role == "AXButton" && $0.label.hasPrefix("Song \(number), ") }
        }
    }

    private func walk(_ element: Any) -> [Element] {
        guard let object = element as? NSObject else { return [] }
        func read(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        }
        let own = Element(role: read("accessibilityRole") as? String ?? "",
                          label: read("accessibilityLabel") as? String ?? "")
        return [own] + (read("accessibilityChildren") as? [Any] ?? []).flatMap { walk($0) }
    }
}
