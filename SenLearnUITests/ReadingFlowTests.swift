import XCTest

final class ReadingFlowTests: XCTestCase {
    @MainActor
    func testWordHuntOnRealOCRAndKokoroPlayback() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-library"]
        app.launch()
        let sample = app.buttons["library.sample"]
        XCTAssertTrue(sample.waitForExistence(timeout:10))
        if !sample.isHittable { app.swipeUp() }
        sample.tap()
        XCTAssertTrue(app.buttons["squirrel"].firstMatch.waitForExistence(timeout:40))
        let start = app.buttons["hunt.start"]
        XCTAssertTrue(start.isEnabled)
        start.tap()
        XCTAssertTrue(app.staticTexts["hunt.prompt"].exists)
        XCTAssertFalse(app.staticTexts["reader.selectedWord"].exists,"The question must not disclose its target.")
        XCTAssertFalse(app.buttons["reader.sentence"].isEnabled)
        capture("hunt-native-question",app)
        for _ in 0..<3 {
            // A temporary synthesis failure remains an explicit, retryable state.
            let audioState = NSPredicate(format:"label == %@ OR label CONTAINS %@", "现在，在书页上找一找。", "声音暂不可用")
            expectation(for:audioState,evaluatedWith:app.staticTexts["hunt.feedback"])
            waitForExpectations(timeout:30)
            if app.staticTexts["hunt.feedback"].label.contains("声音暂不可用") {
                app.buttons["hunt.replay"].tap()
            }
            let ready = NSPredicate(format:"label == %@", "现在，在书页上找一找。")
            expectation(for:ready,evaluatedWith:app.staticTexts["hunt.feedback"])
            waitForExpectations(timeout:60)
            app.buttons["hunt.hint"].tap()
            let answer = app.buttons.matching(NSPredicate(format:"selected == true")).firstMatch
            XCTAssertTrue(answer.waitForExistence(timeout:3),"Hint highlights an actual OCR word.")
            answer.tap()
            // The page's single tap waits for its double-tap zoom recognizer.
            XCTAssertTrue(app.buttons["hunt.next"].waitForExistence(timeout:2),app.debugDescription)
            app.buttons["hunt.next"].tap()
        }
        XCTAssertTrue(app.buttons["hunt.return"].waitForExistence(timeout:10))
        XCTAssertTrue(app.staticTexts["今天和 3 个词打了招呼"].exists)
        capture("hunt-native-reward",app)
        app.buttons["hunt.return"].tap()
        XCTAssertTrue(start.waitForExistence(timeout:5))
        start.tap()
        app.buttons["reader.next"].tap()
        XCTAssertTrue(app.buttons["tiny"].firstMatch.waitForExistence(timeout:35))
        XCTAssertFalse(app.buttons["hunt.exit"].exists,"Changing the page discards old questions.")
        app.buttons["tiny"].firstMatch.tap()
        XCTAssertEqual(app.staticTexts["reader.selectedWord"].label,"tiny")
        app.buttons["reader.back"].tap()
        app.buttons["library.forest"].tap()
        let stickers = app.segmentedControls.buttons.matching(NSPredicate(format: "label CONTAINS %@", "小贴纸")).firstMatch
        XCTAssertTrue(stickers.waitForExistence(timeout: 5))
        XCTAssertTrue(stickers.label.contains("1"))
        stickers.tap()
        XCTAssertTrue(app.staticTexts["Forest Friends · 示例"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testCompactReadingAndSettings() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-library"]
        app.launch()
        let sample = app.buttons["library.sample"]
        for _ in 0..<4 where !sample.isHittable { app.swipeUp() }
        XCTAssertTrue(sample.waitForExistence(timeout: 8))
        sample.tap()
        let squirrel = app.buttons["squirrel"].firstMatch
        XCTAssertTrue(squirrel.waitForExistence(timeout: 35))
        squirrel.tap()
        XCTAssertEqual(app.staticTexts["reader.selectedWord"].label, "squirrel")
        XCTAssertTrue(app.buttons["reader.replay"].isHittable)
        capture("reader-compact", app)
        if app.buttons["停止"].exists { app.buttons["停止"].tap() }
        app.buttons["reader.settings"].tap()
        let night = app.buttons["settings.theme.night"]
        let settings = app.scrollViews["settings.scroll"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        for _ in 0..<6 where !night.isHittable { settings.swipeUp() }
        XCTAssertTrue(night.isHittable)
        night.tap()
        app.buttons["完成"].tap()
        XCTAssertEqual(app.staticTexts["reader.selectedWord"].label, "squirrel")
        XCTAssertEqual(app.staticTexts["reader.pageCounter"].label, "1 / 2")
        capture("reader-compact-night", app)
    }

    @MainActor
    func testImportOCRReadingThemesAndRestore() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-library"]
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        let sample = app.buttons["library.sample"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        if !sample.isHittable { app.swipeUp() }
        sample.tap()
        let squirrel = app.buttons["squirrel"].firstMatch
        XCTAssertTrue(squirrel.waitForExistence(timeout: 40), app.debugDescription)
        squirrel.tap()
        XCTAssertEqual(app.staticTexts["reader.selectedWord"].label, "squirrel")
        XCTAssertTrue(app.buttons["reader.sentence"].isEnabled)
        app.buttons["reader.sentence"].tap()
        capture("reader-forest", app)
        if app.buttons["停止"].exists { app.buttons["停止"].tap() }
        app.buttons["reader.next"].tap()
        let tiny = app.buttons["tiny"].firstMatch
        XCTAssertTrue(tiny.waitForExistence(timeout: 35))
        tiny.tap()
        if app.buttons["停止"].exists { app.buttons["停止"].tap() }
        XCTAssertEqual(app.staticTexts["reader.pageCounter"].label, "2 / 2")

        app.buttons["reader.settings"].tap()
        XCTAssertTrue(app.buttons["settings.theme.night"].waitForExistence(timeout: 5))
        app.buttons["settings.theme.night"].tap()
        capture("settings-night", app)
        app.buttons["完成"].tap()
        XCTAssertEqual(app.staticTexts["reader.selectedWord"].label, "tiny")
        XCTAssertEqual(app.staticTexts["reader.pageCounter"].label, "2 / 2")
        capture("reader-night", app)

        app.terminate()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        XCTAssertTrue(app.staticTexts["reader.pageCounter"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["reader.pageCounter"].label, "2 / 2")
        XCTAssertFalse(app.buttons["停止"].exists, "Restoring a book must never auto-play.")
        app.buttons["reader.settings"].tap()
        XCTAssertEqual(app.buttons["settings.theme.night"].value as? String, "已选中")
        app.buttons["恢复默认主题"].tap()
        app.buttons["完成"].tap()
        XCTAssertEqual(app.staticTexts["reader.pageCounter"].label, "2 / 2")

        XCUIDevice.shared.orientation = .portrait
        capture("reader-portrait", app)
        app.buttons["reader.back"].tap()
        XCTAssertTrue(app.staticTexts["我的书架"].waitForExistence(timeout: 5))
        capture("library", app)
    }

    @MainActor
    func testRotationPreviewCancelSaveAndReadAgain() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-library"]
        app.launch()
        let sample = app.buttons["library.sample"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        if !sample.isHittable { app.swipeUp() }
        sample.tap()
        let squirrel = app.buttons["squirrel"].firstMatch
        XCTAssertTrue(squirrel.waitForExistence(timeout: 40))
        squirrel.tap()
        app.buttons["reader.more"].tap()
        app.buttons["reader.rotate"].tap()
        XCTAssertFalse(app.buttons["rotation.save"].isEnabled)
        app.buttons["rotation.right"].tap()
        capture("rotation-preview", app)
        app.buttons["rotation.cancel"].tap()
        XCTAssertEqual(app.staticTexts["reader.selectedWord"].label, "squirrel")
        app.buttons["reader.more"].tap()
        app.buttons["reader.rotate"].tap()
        app.buttons["rotation.right"].tap()
        app.buttons["rotation.save"].tap()
        XCTAssertTrue(app.buttons["reader.more"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["reader.selectedWord"].exists)
        XCTAssertEqual(app.staticTexts["reader.pageCounter"].label, "1 / 2")
        capture("reader-rotated", app)
        app.buttons["reader.more"].tap()
        let rotate = app.buttons["reader.rotate"]
        let enabled = NSPredicate(format: "exists == true AND enabled == true")
        expectation(for: enabled, evaluatedWith: rotate)
        waitForExpectations(timeout: 40)
        rotate.tap()
        app.buttons["rotation.left"].tap()
        app.buttons["rotation.save"].tap()
        XCTAssertTrue(squirrel.waitForExistence(timeout: 40))
        squirrel.tap()
        XCTAssertEqual(app.staticTexts["reader.selectedWord"].label, "squirrel")
        capture("reader-after-rotation", app)
        app.terminate()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        XCTAssertTrue(squirrel.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["reader.pageCounter"].label, "1 / 2")
    }

    @MainActor
    func testKokoroSettingsBilingualPreviewAndExplicitSystemChoice() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-library"]
        app.launch()
        app.buttons["library.settings"].tap()
        let chinese = app.buttons["settings.testChinese"]
        let scroll = app.scrollViews["settings.scroll"]
        for _ in 0..<6 where !chinese.isHittable { scroll.swipeUp() }
        XCTAssertTrue(chinese.isHittable)
        XCTAssertTrue(app.staticTexts["中文和英文声音已随应用安装，可直接离线朗读。"].exists)
        let styles = app.segmentedControls["settings.voiceStyle"]
        XCTAssertTrue(styles.buttons["童趣女声"].exists)
        styles.buttons["童趣女声"].tap()
        chinese.tap()
        XCTAssertTrue(app.staticTexts["settings.synthesisSummary"].waitForExistence(timeout: 40))
        capture("kokoro-settings", app)
        if app.buttons["停止试听"].exists { app.buttons["停止试听"].tap() }
        app.buttons["settings.testEnglish"].tap()
        styles.buttons["清亮女声"].tap()
        XCTAssertFalse(app.buttons["停止试听"].exists, "Changing style must stop the previous preview.")
        app.segmentedControls["settings.speechEngine"].buttons["系统声音"].tap()
        XCTAssertFalse(app.buttons["停止试听"].exists)
        app.segmentedControls["settings.speechEngine"].buttons["Kokoro 离线声音"].tap()
        app.buttons["完成"].tap()
        app.terminate()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        app.buttons["library.settings"].tap()
        for _ in 0..<6 where !chinese.isHittable { scroll.swipeUp() }
        XCTAssertTrue(app.staticTexts["中文和英文声音已随应用安装，可直接离线朗读。"].exists)
        XCTAssertTrue(app.staticTexts["声音稍亮一些，轻快清晰。"].exists)
        app.segmentedControls["settings.voiceStyle"].buttons["童趣女声"].tap()
    }

    @MainActor
    func testFavoriteReviewFocusAndDirectory() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-library"]
        app.launch()
        let sample = app.buttons["library.sample"]
        XCTAssertTrue(sample.waitForExistence(timeout: 15))
        for _ in 0..<4 where !sample.isHittable { app.swipeUp() }
        sample.tap()
        let word = app.buttons["squirrel"].firstMatch
        XCTAssertTrue(word.waitForExistence(timeout: 40))
        word.tap()
        let star = app.buttons["reader.favorite"]
        XCTAssertTrue(star.waitForExistence(timeout: 5))
        star.tap()
        XCTAssertEqual(star.label, "取消收藏")
        let more = app.buttons["reader.more"]
        more.tap()
        app.buttons["reader.focus"].tap()
        XCTAssertTrue(app.buttons["reader.exitFocus"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["reader.word"].exists)
        app.buttons["reader.exitFocus"].tap()
        more.tap()
        app.buttons["reader.forest"].tap()
        XCTAssertTrue(app.buttons["forest.review"].waitForExistence(timeout: 5))
        app.buttons["forest.review"].tap()
        app.buttons["review.reveal"].tap()
        app.buttons["review.remember"].tap()
        XCTAssertTrue(app.buttons["回到生词本"].waitForExistence(timeout: 5))
        app.buttons["回到生词本"].tap()
        app.buttons["完成"].tap()
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        if app.frame.width <= 760 {
            more.tap()
            app.buttons["reader.directory"].tap()
            XCTAssertTrue(app.buttons["directory.1"].waitForExistence(timeout: 5))
            app.buttons["directory.1"].tap()
            XCTAssertEqual(app.staticTexts["reader.pageCounter"].label, "2 / 2")
        }
        app.buttons["reader.back"].tap()
        app.buttons["library.backup"].tap()
        XCTAssertTrue(app.buttons["backup.export"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["backup.restore"].exists)
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
