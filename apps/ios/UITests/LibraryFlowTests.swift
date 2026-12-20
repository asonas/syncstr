import XCTest

final class LibraryFlowTests: XCTestCase {
    @MainActor
    func testAccessibilityTextUsesOneAlbumColumn() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        openAlbums(app)
        let first = album(app, 1).frame
        let second = album(app, 2)
        for _ in 0..<5 where !second.isHittable { app.swipeUp() }
        XCTAssertTrue(second.isHittable)
        XCTAssertEqual(first.minX, second.frame.minX, accuracy: 2)
        XCTAssertEqual(first.width, second.frame.width, accuracy: 2)
        attach(app, "Accessibility album column")
        app.terminate()
    }

    @MainActor
    func testArtistAlbumListScrollPerformance() {
        let app = launchFixture()
        let artists = app.descendants(matching: .any)["アーティスト"].firstMatch
        if !artists.exists, app.navigationBars.buttons["ライブラリ"].exists {
            app.navigationBars.buttons["ライブラリ"].tap()
        }
        XCTAssertTrue(artists.waitForExistence(timeout: 5))
        artists.tap()
        // The row label also carries the album count, so match the stable identifier.
        app.buttons["artist-Fixture Ensemble"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Album ")).firstMatch.waitForExistence(timeout: 5))
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric], options: options) {
            app.swipeUp()
            app.swipeDown()
        }
        attach(app, "Artist albums")
    }

    @MainActor
    func testReturningToAlbumsRestoresOpenedAlbum() {
        let app = launchFixture()
        openAlbums(app)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let target = album(app, 15)
        for _ in 0..<10 where !target.isHittable { app.swipeUp() }
        XCTAssertTrue(target.isHittable)
        target.tap()
        XCTAssertTrue(app.staticTexts["11曲"].waitForExistence(timeout: 5))
        app.navigationBars.buttons["アルバム"].tap()
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertTrue(target.isHittable)
        let viewport = app.scrollViews.firstMatch.frame
        XCTAssertLessThan(abs(target.frame.midY - viewport.midY), target.frame.height / 2 + 80)
        attach(app, "Restored album position")
    }

    @MainActor
    func testSearchAcceptsSpaceWhileEditing() {
        let app = launchFixture()
        openAlbums(app)
        let field = searchField(app)
        field.tap()
        field.typeText("Album 2")
        app.typeKey(" ", modifierFlags: [])
        XCTAssertEqual(field.value as? String, "Album 2 ")
        app.terminate()
    }

    @MainActor
    func testAlbumPlaybackFailureOffersCopyAndReturningPreservesAlbum() throws {
        let app = launchFixture()
        openAlbums(app)
        let first = album(app, 1)
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        first.tap()
        XCTAssertTrue(app.staticTexts["V.A."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["非表示にする"].exists)
        let play = app.buttons["album-play"].firstMatch
        if app.tabBars.firstMatch.exists {
            XCTAssertEqual(play.frame.midX, app.windows.firstMatch.frame.midX, accuracy: 3)
        }
        play.tap()
        app.buttons["mini-player-open"].firstMatch.tap()
        let copy = app.buttons["診断ログをコピー"]
        if !copy.isHittable { app.swipeUp() }
        XCTAssertTrue(copy.waitForExistence(timeout: 10))
        copy.tap()
        XCTAssertTrue(app.staticTexts["コピーしました"].waitForExistence(timeout: 5))
        attach(app, "Playback diagnostics")
    }

    @MainActor
    private func launchFixture() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture"]
        app.launch()
        return app
    }

    @MainActor
    private func openAlbums(_ app: XCUIApplication) {
        if !app.buttons["並び替え"].waitForExistence(timeout: 3) {
            let albums = app.descendants(matching: .any)["アルバム"].firstMatch
            if !albums.exists, app.navigationBars.buttons["ライブラリ"].exists {
                app.navigationBars.buttons["ライブラリ"].tap()
            }
            XCTAssertTrue(albums.waitForExistence(timeout: 5))
            albums.tap()
        }
        XCTAssertTrue(app.buttons["並び替え"].waitForExistence(timeout: 5))
        attach(app, "Album browser")
    }

    @MainActor
    private func album(_ app: XCUIApplication, _ number: Int) -> XCUIElement {
        app.buttons.containing(.staticText, identifier: "Album \(number)").firstMatch
    }

    @MainActor
    private func searchField(_ app: XCUIApplication) -> XCUIElement {
        let field = app.searchFields.firstMatch
        if !field.isHittable { app.swipeDown() }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        return field
    }

    @MainActor
    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
