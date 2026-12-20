import XCTest
@testable import Syncstr

final class PaneRoutesTests: XCTestCase {
    private let pane: (String) -> Bool = { _ in true }
    private let noPane: (String) -> Bool = { _ in false }
    private let albums = PhoneRoute.category(.albums)

    func testListLeavesTheAlbumShownInThePaneOut() {
        XCTAssertEqual(PaneRoutes.list([albums, .album("a")], inPane: pane), [albums])
        XCTAssertEqual(PaneRoutes.list([albums, .album("a")], inPane: noPane), [albums, .album("a")])
    }

    // Opening the artist from the pane pushes only the artist onto the list.
    func testArtistFromThePaneIsOnePush() {
        let path: [PhoneRoute] = [albums, .album("a"), .artist("Artist", origin: "a")]
        XCTAssertEqual(PaneRoutes.list(path, inPane: pane), [albums, .artist("Artist", origin: "a")])
        XCTAssertEqual(PaneRoutes.list(path, inPane: noPane), path)
    }

    // Back from that artist pops one page and returns its album to the pane,
    // so the list does not have to pop the album during the same transition.
    func testBackFromTheArtistRestoresTheAlbumInThePane() {
        let path: [PhoneRoute] = [albums, .album("a"), .artist("Artist", origin: "a")]
        let restored = PaneRoutes.path(from: [albums], replacing: path, inPane: pane)
        XCTAssertEqual(restored, [albums, .album("a")])
        XCTAssertEqual(PaneRoutes.list(restored, inPane: pane), [albums])
    }

    func testListChangesKeepTheirMeaningWithoutAPane() {
        let path: [PhoneRoute] = [albums, .album("a"), .artist("Artist", origin: "a")]
        XCTAssertEqual(PaneRoutes.path(from: [albums, .album("a")], replacing: path, inPane: noPane),
                       [albums, .album("a")])
    }

    func testSelectingAnotherAlbumReplacesThePane() {
        let path: [PhoneRoute] = [albums, .album("a")]
        XCTAssertEqual(PaneRoutes.path(from: [albums, .album("b")], replacing: path, inPane: pane),
                       [albums, .album("b")])
        XCTAssertEqual(PaneRoutes.path(from: [], replacing: path, inPane: pane), [])
    }

    func testAlbumOpenedFromTheArtistKeepsTheArtistInTheList() {
        let path: [PhoneRoute] = [albums, .album("a"), .artist("Artist", origin: "a"), .album("b")]
        let list = PaneRoutes.list(path, inPane: pane)
        XCTAssertEqual(list, [albums, .artist("Artist", origin: "a")])
        // Writing back an unchanged list keeps the album in the pane.
        XCTAssertEqual(PaneRoutes.path(from: list, replacing: path, inPane: pane), path)
        XCTAssertEqual(PaneRoutes.path(from: [albums], replacing: path, inPane: pane), [albums, .album("a")])
    }
}
