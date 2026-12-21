import XCTest

final class AppearanceFlowTests: XCTestCase {
    @MainActor
    func testRelaunchInSettingsKeepsTheAlbumUnderneath() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = XCUIApplication.japaneseLaunchArguments + ["--ui-fixture"]
        app.launchEnvironment["SYNCSTR_UI_LIBRARY_ID"] = UUID().uuidString
        app.launch()
        let album = app.buttons.containing(.staticText, identifier: "Album 1").firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 10))
        album.tap()
        XCTAssertTrue(app.buttons["album-play"].firstMatch.waitForExistence(timeout: 5))
        openSettings(app)
        let back = app.buttons["ライブラリへ戻る"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()

        XCTAssertTrue(back.waitForExistence(timeout: 10))
        back.tap()
        XCTAssertTrue(app.buttons["album-play"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Album 1"].firstMatch.exists)
    }

    @MainActor
    func testLightLibraryAndPlayerUnderSystemAppearance() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = XCUIApplication.japaneseLaunchArguments + ["--ui-fixture", "--reset-appearance"]
        app.launch()
        openSettings(app)
        capture(app, "Initial system appearance")
        choose("ライト", app)
        showAlbum(app)
        let current = app.buttons["track-fixture-0"].firstMatch
        current.tap()
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "選択中"), object: current)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 15), .completed)
        capture(app, "Light selected row after preparation")
        app.buttons["mini-player-open"].firstMatch.tap()
        capture(app, "Light full player")
        app.terminate()
    }

    @MainActor
    func testAppearanceChangesImmediatelyAndSurvivesRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = XCUIApplication.japaneseLaunchArguments + ["--ui-fixture", "--reset-appearance"]
        app.launch()
        openSettings(app)
        let picker = app.buttons["appearance-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(picker.label.contains("システムに合わせる") || (picker.value as? String) == "システムに合わせる")
        choose("ライト", app)
        capture(app, "Light settings")
        showAlbum(app)
        capture(app, "Light album detail")
        let current = app.buttons["track-fixture-0"].firstMatch
        current.tap()
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "選択中"), object: current)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 15), .completed)
        capture(app, "Light current track")
        app.terminate()
        app.launchArguments = XCUIApplication.japaneseLaunchArguments + ["--ui-fixture"]
        app.launch()
        openSettings(app)
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(picker.label.contains("ライト") || (picker.value as? String) == "ライト")
        choose("ダーク", app)
        capture(app, "Dark settings")
        showAlbum(app)
        capture(app, "Dark album detail")
        app.terminate()
        app.launch()
        openSettings(app)
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(picker.label.contains("ダーク") || (picker.value as? String) == "ダーク")
        choose("システムに合わせる", app)
        capture(app, "System settings")
        app.terminate()
    }

    @MainActor
    private func choose(_ title: String, _ app: XCUIApplication) {
        app.buttons["appearance-picker"].tap()
        app.buttons[title].firstMatch.tap()
    }

    @MainActor
    private func openSettings(_ app: XCUIApplication) {
        if app.tabBars.buttons["設定"].exists { app.tabBars.buttons["設定"].tap() }
        else {
            if app.navigationBars.buttons["ライブラリ"].exists { app.navigationBars.buttons["ライブラリ"].tap() }
            let settings = app.staticTexts["設定"].firstMatch
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            settings.tap()
        }
    }

    @MainActor
    private func showAlbum(_ app: XCUIApplication) {
        app.buttons["ライブラリへ戻る"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["最近追加した項目"].firstMatch.waitForExistence(timeout: 5))
        let albums = app.descendants(matching: .any)["アルバム"].firstMatch
        if !albums.exists, app.navigationBars.buttons["ライブラリ"].exists {
            app.navigationBars.buttons["ライブラリ"].tap()
        }
        XCTAssertTrue(albums.waitForExistence(timeout: 5))
        albums.tap()
        XCTAssertTrue(app.buttons["並び替え"].waitForExistence(timeout: 5))
        let album = app.buttons.containing(.staticText, identifier: "Album 1").firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 5))
        album.tap()
        XCTAssertTrue(app.staticTexts["V.A."].waitForExistence(timeout: 5))
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ title: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
