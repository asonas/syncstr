import XCTest

/// Run on a dedicated, clean simulator. This test connects to the public sample library.
final class StorePreviewTests: XCTestCase {
    @MainActor
    func testSampleLibrary() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SYNCSTR_STORE_PREVIEW"] == "1")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"]
        app.launch()

        func capture(_ name: String) {
            let attachment = XCTAttachment(data: XCUIScreen.main.screenshot().pngRepresentation,
                                          uniformTypeIdentifier: "public.png")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        let entry = app.buttons["ホストに接続"].firstMatch
        if entry.waitForExistence(timeout: 6) {
            entry.tap()
            let samples = app.buttons["open-sample-library"].firstMatch
            XCTAssertTrue(samples.waitForExistence(timeout: 6))
            samples.tap()
            let confirm = app.buttons["接続"].firstMatch
            guard confirm.waitForExistence(timeout: 25) else {
                capture("Connection")
                return XCTFail("Sample library could not be reached")
            }
            confirm.tap()
        }
        let afterRain = app.buttons["album-record-1"].firstMatch
        guard afterRain.waitForExistence(timeout: 25) else {
            capture("Library")
            return XCTFail("After Rain was not visible")
        }
        // Allow the separately fetched cover images to finish rendering for the store.
        try await Task.sleep(for: .seconds(4))
        let albums = app.descendants(matching: .any)["アルバム"].firstMatch
        if albums.exists && albums.isHittable { albums.tap() }
        let album = app.buttons.containing(.staticText, identifier: "After Rain").firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 8))
        try await Task.sleep(for: .seconds(2))
        capture("01-Albums")
        album.tap()
        let play = app.buttons["album-play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 8))
        try await Task.sleep(for: .seconds(1))
        capture("02-Album")
        let save = app.buttons["album-save"].firstMatch
        save.tap()
        let download = app.buttons["この端末に保存"].firstMatch
        if download.waitForExistence(timeout: 3) { download.tap() }
        else { app.tap() }
        try await Task.sleep(for: .seconds(4))
        play.tap()
        let player = app.buttons["mini-player-open"].firstMatch
        XCTAssertTrue(player.waitForExistence(timeout: 10))
        player.tap()
        try await Task.sleep(for: .seconds(3))
        capture("03-Player")
        app.terminate()
    }
}
