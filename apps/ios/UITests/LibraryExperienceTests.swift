import XCTest

final class LibraryExperienceTests: XCTestCase {
    @MainActor
    func testBandcampWishlistOpensReleaseAndReturnsToLibrary() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = XCUIApplication.japaneseLaunchArguments + ["--ui-fixture"]
        app.launch()
        let open = app.buttons["bandcamp-open"].firstMatch
        if !open.waitForExistence(timeout: 5), app.navigationBars.buttons["ライブラリ"].exists {
            app.navigationBars.buttons["ライブラリ"].tap()
        }
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        capture(app, "Bandcamp library entry")
        open.tap()
        let bookmark = app.buttons["bandcamp-wishlist-toggle"].firstMatch
        XCTAssertTrue(bookmark.waitForExistence(timeout: 10))
        XCTAssertTrue(app.webViews.staticTexts["Fixture Ensemble"].firstMatch.waitForExistence(timeout: 10))
        if bookmark.label.contains("削除") { bookmark.tap() }
        bookmark.tap()
        capture(app, "Bandcamp release")
        app.buttons["欲しいものリスト"].firstMatch.tap()
        let saved = app.buttons.containing(.staticText, identifier: "blue sky").firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        capture(app, "Bandcamp wishlist")
        saved.tap()
        XCTAssertTrue(bookmark.waitForExistence(timeout: 5))
        XCTAssertTrue(app.webViews.staticTexts["Fixture Ensemble"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(bookmark.label.contains("削除"))
        bookmark.tap()
        app.buttons["欲しいものリスト"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["欲しいものリストは空です"].waitForExistence(timeout: 5))
        app.buttons["bandcamp-close"].firstMatch.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        app.terminate()
    }

    @MainActor
    func testRelaunchRestoresArtistAlbumAndBackPath() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = XCUIApplication.japaneseLaunchArguments + ["--ui-fixture"]
        app.launchEnvironment["SYNCSTR_UI_LIBRARY_ID"] = UUID().uuidString
        app.launch()
        let albums = app.descendants(matching: .any)["アルバム"].firstMatch
        if !albums.exists, app.navigationBars.buttons["ライブラリ"].exists {
            app.navigationBars.buttons["ライブラリ"].tap()
        }
        XCTAssertTrue(albums.waitForExistence(timeout: 10))
        albums.tap()
        let target = app.buttons.containing(.staticText, identifier: "Album 15").firstMatch
        XCTAssertTrue(app.buttons["並び替え"].waitForExistence(timeout: 5))
        for _ in 0..<10 where !target.isHittable { app.swipeUp() }
        XCTAssertTrue(target.isHittable)
        target.tap()
        let artist = app.buttons["Fixture Ensemble"].firstMatch
        XCTAssertTrue(artist.waitForExistence(timeout: 5))
        artist.tap()
        let title = app.navigationBars["Fixture Ensemble"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()

        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        capture(app, "Restored artist")
        title.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["album-play"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Album 15"].exists)
        app.navigationBars.buttons["アルバム"].firstMatch.tap()
        XCTAssertTrue(app.buttons["並び替え"].waitForExistence(timeout: 5))
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertTrue(target.isHittable)
        let viewport = app.scrollViews.firstMatch.frame
        XCTAssertLessThan(abs(target.frame.midY - viewport.midY), target.frame.height / 2 + 80)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        capture(app, "Restored album list")
    }

    @MainActor
    func testRelaunchOpensThePlayerPausedWithoutRepeatingPlayback() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = XCUIApplication.japaneseLaunchArguments + ["--ui-fixture"]
        app.launchEnvironment["SYNCSTR_UI_LIBRARY_ID"] = UUID().uuidString
        app.launch()
        let album = app.buttons.containing(.staticText, identifier: "Album 1").firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 10))
        album.tap()
        app.buttons["album-play"].firstMatch.tap()
        app.buttons["mini-player-open"].firstMatch.tap()
        let toggle = app.buttons["player-toggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()

        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.label, "再生")
        XCTAssertTrue(toggle.isEnabled)
        XCTAssertFalse(app.buttons["診断ログをコピー"].exists)
        capture(app, "Restored paused player")
    }

    @MainActor
    func testRelaunchRestoresNestedPlaylistAfterCatalogLoads() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = XCUIApplication.japaneseLaunchArguments + ["--ui-fixture"]
        app.launchEnvironment["SYNCSTR_UI_LIBRARY_ID"] = UUID().uuidString
        app.launch()
        let browse = app.staticTexts["すべてのプレイリスト"].firstMatch
        XCTAssertTrue(browse.waitForExistence(timeout: 10))
        browse.tap()
        app.staticTexts["Mix Folder"].firstMatch.tap()
        app.staticTexts["Live Set"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Live Set"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()

        XCTAssertTrue(app.navigationBars["Live Set"].waitForExistence(timeout: 10))
        capture(app, "Restored playlist")
        app.navigationBars.buttons["Mix Folder"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["beta set"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testPlaylistNameOrderAtRootAndInsideFolder() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = XCUIApplication.japaneseLaunchArguments + ["--ui-fixture"]
        app.launch()
        let browse = app.staticTexts["すべてのプレイリスト"].firstMatch
        XCTAssertTrue(browse.waitForExistence(timeout: 10))
        browse.tap()

        func assertOrder(_ names: [String]) {
            var previousY: CGFloat = -.infinity
            for name in names {
                let label = app.staticTexts[name].firstMatch
                XCTAssertTrue(label.waitForExistence(timeout: 5), name)
                XCTAssertGreaterThan(label.frame.midY, previousY, name)
                previousY = label.frame.midY
            }
        }
        assertOrder(["Mix Folder", "Alpha Mix", "Zoo Mix"])
        app.staticTexts["Mix Folder"].firstMatch.tap()
        assertOrder(["Live Set", "beta set"])
    }

    @MainActor
    func testAlbumActionsAndCenteredArtistNavigation() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = XCUIApplication.japaneseLaunchArguments + ["--ui-fixture"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["最近追加した項目"].firstMatch.waitForExistence(timeout: 5))
        let albums = app.descendants(matching: .any)["アルバム"].firstMatch
        if albums.exists { albums.tap() }
        let album = app.buttons.containing(.staticText, identifier: "Album 2").firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: album)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
        let albumID = album.identifier
        XCTAssertTrue(albumID.hasPrefix("album-"))
        album.tap()
        let play = app.buttons["album-play"].firstMatch
        let shuffle = app.buttons["album-shuffle"].firstMatch
        let save = app.buttons["album-save"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        XCTAssertLessThan(shuffle.frame.midX, play.frame.midX)
        XCTAssertGreaterThan(save.frame.midX, play.frame.midX)
        if app.tabBars.firstMatch.exists {
            XCTAssertEqual(play.frame.midX, app.windows.firstMatch.frame.midX, accuracy: 3)
        }
        capture(app, "Album actions before saving")
        app.buttons["bandcamp-album"].firstMatch.tap()
        XCTAssertTrue(app.webViews.staticTexts["Fixture Ensemble Album 2"].firstMatch.waitForExistence(timeout: 12))
        app.buttons["bandcamp-close"].firstMatch.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        XCTAssertTrue(app.buttons["この端末に保存"].waitForExistence(timeout: 5))
        app.tap()
        app.buttons["Fixture Ensemble"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Fixture Ensemble"].waitForExistence(timeout: 5))
        let origin = app.buttons[albumID].firstMatch
        XCTAssertTrue(origin.waitForExistence(timeout: 5))
        let viewport = app.scrollViews.firstMatch.frame
        let visibleTop = max(viewport.minY, app.navigationBars["Fixture Ensemble"].frame.maxY)
        let tabBar = app.tabBars.firstMatch
        let visibleBottom = tabBar.exists ? min(viewport.maxY, tabBar.frame.minY) : viewport.maxY
        capture(app, "Artist origin album centered")
        XCTAssertEqual(origin.frame.midY, (visibleTop + visibleBottom) / 2, accuracy: 20)
        app.buttons["bandcamp-artist"].firstMatch.tap()
        XCTAssertTrue(app.webViews.staticTexts["Fixture Ensemble"].firstMatch.waitForExistence(timeout: 12))
        app.buttons["bandcamp-close"].firstMatch.tap()
        XCTAssertTrue(origin.waitForExistence(timeout: 5))
        XCTAssertTrue(origin.isHittable)
        app.navigationBars["Fixture Ensemble"].buttons.firstMatch.tap()
        play.tap()
        let mini = app.buttons["mini-player-open"].firstMatch
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        if app.buttons["閉じる"].exists { app.buttons["閉じる"].tap() }
        let expanded = mini.frame.midY
        capture(app, "Expanded mini-player")
        app.swipeUp()
        if app.tabBars.firstMatch.exists {
            let collapsed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                mini.frame.midY > expanded + 10
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [collapsed], timeout: 5), .completed)
        }
        capture(app, "Mini-player after scrolling")
        if app.tabBars.firstMatch.exists {
            let compact = mini.frame.midY
            app.swipeDown()
            let expandedAgain = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                mini.frame.midY < compact - 10
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expandedAgain], timeout: 5), .completed)
        }
        app.terminate()
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ title: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
