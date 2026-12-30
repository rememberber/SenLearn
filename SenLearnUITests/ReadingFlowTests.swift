import XCTest

final class ReadingFlowTests: XCTestCase {
    @MainActor
    func testLocalBackupExportIsExplicitAndNoImplicitSharing() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app=XCUIApplication()
        app.launchArguments=["--ui-testing","--reset-library"]
        app.launch()
        let sample=app.buttons["library.sample"]
        XCTAssertTrue(sample.waitForExistence(timeout:10))
        if !sample.isHittable { app.swipeUp() }
        sample.tap()
        XCTAssertTrue(app.buttons["squirrel"].firstMatch.waitForExistence(timeout:40))
        app.buttons["reader.settings"].tap()
        let settings=app.scrollViews["settings.scroll"]
        let entry=app.buttons["settings.libraryBackup"]
        for _ in 0..<8 where !entry.isHittable { settings.swipeUp() }
        XCTAssertTrue(entry.isHittable)
        entry.tap()
        let create=app.buttons["backup.create"]
        XCTAssertTrue(create.waitForExistence(timeout:5))
        create.tap()
        let share=app.buttons["backup.share"]
        XCTAssertTrue(share.waitForExistence(timeout:60))
        XCTAssertTrue(app.buttons["backup.pick"].exists)
        // Creating a backup never exposes the actual system share action.
        XCTAssertFalse(app.buttons["backup.authorizedShare"].exists)
        for _ in 0..<4 where !share.isHittable { app.swipeUp() }
        XCTAssertTrue(share.isHittable)
        share.tap()
        let gate=app.alerts["请家长确认导出"]
        XCTAssertTrue(gate.waitForExistence(timeout:5))
        XCTAssertTrue(gate.buttons["验证设备身份"].exists)
        gate.buttons["取消"].tap()
        XCTAssertFalse(app.buttons["backup.authorizedShare"].exists)
        XCTAssertTrue(app.buttons["完成"].exists)
    }

    @MainActor
    func testAccessibilityTextSizeSettingsAndReaderControls() throws {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["--ui-testing","--reset-library","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityM"]
        app.launch()
        let settings=app.buttons["library.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout:10))
        settings.tap()
        let marker=app.descendants(matching:.any)["settings.accessibilityLayout"].firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout:10),"The actual app must receive accessibility Dynamic Type, not just simulate the styling.")
        let scroll=app.scrollViews["settings.scroll"]
        let night=app.buttons["settings.theme.night"]
        for _ in 0..<8 where !night.isHittable { scroll.swipeUp() }
        XCTAssertTrue(night.isHittable)
        night.tap()
        XCTAssertEqual(night.value as? String,"已选中")
        capture("accessibility-settings",app)
        app.buttons["完成"].tap()
        let sample=app.buttons["library.sample"]
        for _ in 0..<8 where !sample.isHittable {app.swipeUp()}
        XCTAssertTrue(sample.isHittable)
        sample.tap()
        let counter=app.staticTexts["reader.pageCounter"]
        XCTAssertTrue(counter.waitForExistence(timeout:40))
        XCTAssertEqual(counter.label,"1 / 2")
        let squirrel=app.buttons["squirrel"].firstMatch
        XCTAssertTrue(squirrel.waitForExistence(timeout:40))
        XCTAssertTrue(squirrel.isHittable)
        squirrel.tap()
        let selected=app.staticTexts["reader.selectedWord"]
        XCTAssertTrue(selected.waitForExistence(timeout:5))
        XCTAssertEqual(selected.label,"squirrel")
        XCTAssertTrue(app.buttons["reader.settings"].isHittable)
        XCTAssertTrue(app.buttons["reader.explore"].isHittable)
        XCTAssertTrue(app.buttons["reader.back"].isHittable)
        capture("accessibility-reader",app)
        app.buttons["reader.back"].tap()
        XCTAssertTrue(app.staticTexts["我的书架"].waitForExistence(timeout:10))
    }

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
    }

    @MainActor
    func testCompactReadingAndSettings() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--reset-library"]
        app.launch()
        // A device-orientation request before launch can leave the iPad app in
        // its previous landscape interface. Validate the actual window, not the sensor.
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout:10))
        if window.frame.width >= window.frame.height {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        XCUIDevice.shared.orientation = .portrait
        let portraitWindow = NSPredicate { object, _ in
            guard let window = object as? XCUIElement, window.exists else { return false }
            return window.frame.height > window.frame.width
        }
        expectation(for:portraitWindow,evaluatedWith:window)
        waitForExpectations(timeout:15)
        XCTAssertGreaterThan(window.frame.height,window.frame.width)
        let sample = app.buttons["library.sample"]
        for _ in 0..<4 where !sample.isHittable { app.swipeUp() }
        XCTAssertTrue(sample.waitForExistence(timeout: 8))
        sample.tap()
        let squirrel = app.buttons["squirrel"].firstMatch
        #if arch(x86_64)
        // Real Vision OCR under a heavily loaded hosted Intel simulator can take
        // more than 35s. The exact word must still appear before interacting.
        let recognitionBudget: TimeInterval = 120
        #else
        let recognitionBudget: TimeInterval = 35
        #endif
        XCTAssertTrue(squirrel.waitForExistence(timeout: recognitionBudget))
        let readyWord=NSPredicate { object, _ in
            guard let word=object as? XCUIElement,word.exists,word.isHittable else{return false}
            let frame=word.frame
            return frame.width > frame.height && window.frame.contains(frame)
        }
        expectation(for:readyWord,evaluatedWith:squirrel)
        waitForExpectations(timeout:10)
        squirrel.tap()
        let selected=app.staticTexts["reader.selectedWord"]
        XCTAssertTrue(selected.waitForExistence(timeout:5),app.debugDescription)
        XCTAssertEqual(selected.label, "squirrel")
        XCTAssertTrue(app.buttons["reader.replay"].isHittable)
        capture("reader-compact", app)
        // A short word may finish between an accessibility query and tap.
        // Wait for the transient playback control to be gone rather than
        // attempting a stop action which this settings test does not require.
        waitForPlaybackToSettle(app.buttons["停止"])
        let settingsButton = app.buttons["reader.settings"]
        XCTAssertTrue(settingsButton.waitForExistence(timeout: 10))
        XCTAssertTrue(settingsButton.isHittable)
        settingsButton.tap()
        let night = app.buttons["settings.theme.night"]
        let settings = app.scrollViews["settings.scroll"]
        // Allow a loaded simulator to finish the native sheet transition; the
        // actual settings scroll view and interactive theme still must appear.
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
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
        // Page navigation owns cancellation of the previous page's speech.
        app.buttons["reader.next"].tap()
        let tiny = app.buttons["tiny"].firstMatch
        XCTAssertTrue(tiny.waitForExistence(timeout: 35))
        tiny.tap()
        waitForPlaybackToSettle(app.buttons["停止"])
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
        let parentTools = app.buttons["reader.more"]
        XCTAssertTrue(parentTools.isHittable)
        parentTools.tap()
        let rotateAction = app.buttons["reader.rotate"]
        XCTAssertTrue(rotateAction.waitForExistence(timeout: 5))
        XCTAssertTrue(rotateAction.isHittable)
        rotateAction.tap()
        prepareRotation(app, direction: "right", previewDegrees: 90)
        capture("rotation-preview", app)
        app.buttons["rotation.cancel"].tap()
        expectation(for:NSPredicate(format:"exists == false"),evaluatedWith:app.buttons["rotation.cancel"])
        waitForExpectations(timeout:10)
        XCTAssertEqual(app.staticTexts["reader.selectedWord"].label, "squirrel")
        parentTools.tap()
        XCTAssertTrue(rotateAction.waitForExistence(timeout: 5))
        rotateAction.tap()
        prepareRotation(app, direction: "right", previewDegrees: 90)
        app.buttons["rotation.save"].tap()
        expectation(for:NSPredicate(format:"exists == false"),evaluatedWith:app.buttons["rotation.save"])
        waitForExpectations(timeout:15)
        let counter=app.staticTexts["reader.pageCounter"]
        expectation(for:NSPredicate(format:"value == %@", "纵向书页，已识别"),evaluatedWith:counter)
        waitForExpectations(timeout:40)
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
        prepareRotation(app, direction: "left", previewDegrees: 270)
        app.buttons["rotation.save"].tap()
        expectation(for:NSPredicate(format:"exists == false"),evaluatedWith:app.buttons["rotation.save"])
        waitForExpectations(timeout:15)
        expectation(for:NSPredicate(format:"value == %@", "横向书页，已识别"),evaluatedWith:counter)
        waitForExpectations(timeout:40)
        XCTAssertTrue(squirrel.waitForExistence(timeout: 40))
        // Existence alone can return a still-present vertical OCR target behind
        // the asynchronously dismissing rotation sheet. Require a real new
        // horizontal word box that can be tapped without a coordinate workaround.
        let horizontalHit=NSPredicate { object,_ in
            guard let element=object as? XCUIElement,element.exists,element.isHittable else{return false}
            return element.frame.width > element.frame.height
        }
        expectation(for:horizontalHit,evaluatedWith:squirrel)
        waitForExpectations(timeout:10)
        XCTAssertTrue(squirrel.isHittable)
        XCTAssertGreaterThan(squirrel.frame.width,squirrel.frame.height)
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
        // Starting the next preview owns cancellation of the preceding one.
        // Do not race the disappearing optional stop control.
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
    func testRegionReviewAndBookmarkedPageDirectory() throws {
        continueAfterFailure=false
        XCUIDevice.shared.orientation = .portrait
        let app=XCUIApplication()
        app.launchArguments=["--ui-testing","--reset-library"]
        app.launch()
        let sample=app.buttons["library.sample"]
        XCTAssertTrue(sample.waitForExistence(timeout:10))
        if !sample.isHittable {app.swipeUp()}
        sample.tap()
        XCTAssertTrue(app.buttons["squirrel"].firstMatch.waitForExistence(timeout:40))
        app.buttons["reader.more"].tap()
        let correction=app.buttons["reader.correction"]
        XCTAssertTrue(correction.waitForExistence(timeout:10))
        correction.tap()
        let review=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "correction.region.")).firstMatch
        for _ in 0..<4 where !review.isHittable {app.swipeUp()}
        XCTAssertTrue(review.waitForExistence(timeout:10))
        XCTAssertTrue(review.isHittable)
        review.tap()
        let recognize=app.buttons["region.analyze"]
        for _ in 0..<4 where !recognize.isHittable {app.swipeUp()}
        XCTAssertTrue(recognize.waitForExistence(timeout:10))
        XCTAssertTrue(recognize.isHittable)
        recognize.tap()
        let preview=app.staticTexts["region.result"]
        XCTAssertTrue(preview.waitForExistence(timeout:45))
        XCTAssertFalse(preview.label.isEmpty)
        if !preview.isHittable {app.swipeUp()}
        XCTAssertTrue(preview.isHittable)
        XCTAssertTrue(app.buttons["region.apply"].isEnabled)
        capture("region-review",app)
        app.buttons["region.apply"].tap()
        let save=app.buttons["correction.save"]
        XCTAssertTrue(save.waitForExistence(timeout:10))
        save.tap()
        XCTAssertTrue(app.buttons["reader.directory"].waitForExistence(timeout:10))
        app.buttons["reader.directory"].tap()
        let bookmark=app.buttons["directory.bookmark.1"]
        XCTAssertTrue(bookmark.waitForExistence(timeout:10))
        bookmark.tap()
        expectation(for:NSPredicate(format:"label == %@", "移除书签"),evaluatedWith:bookmark)
        waitForExpectations(timeout:5)
        XCTAssertEqual(bookmark.label,"移除书签")
        let only=app.segmentedControls["directory.filter"].buttons["只看书签"]
        XCTAssertTrue(only.waitForExistence(timeout:5))
        XCTAssertTrue(only.isHittable)
        XCTAssertEqual(app.staticTexts["directory.visibleCount"].label,"显示 2 页")
        only.tap()
        expectation(for:NSPredicate(format:"label == %@", "显示 1 页"),evaluatedWith:app.staticTexts["directory.visibleCount"])
        waitForExpectations(timeout:5)
        XCTAssertTrue(app.buttons["directory.page.1"].exists)
        expectation(for:NSPredicate(format:"exists == false"),evaluatedWith:app.buttons["directory.page.2"])
        waitForExpectations(timeout:5)
        XCTAssertFalse(app.buttons["directory.page.2"].exists)
        capture("bookmarked-directory",app)
        app.buttons["directory.page.1"].tap()
        XCTAssertTrue(app.staticTexts["reader.pageCounter"].waitForExistence(timeout:10))
        XCTAssertEqual(app.staticTexts["reader.pageCounter"].label,"1 / 2")
        // Real continuous reading starts, and explicit navigation cancels it.
        let continuous=app.buttons["reader.continuous"]
        XCTAssertTrue(continuous.isHittable)
        continuous.tap()
        XCTAssertTrue(app.staticTexts["reader.reading"].waitForExistence(timeout:10))
        app.buttons["reader.next"].tap()
        expectation(for:NSPredicate(format:"exists == false"),evaluatedWith:app.staticTexts["reader.reading"])
        waitForExpectations(timeout:5)
        XCTAssertFalse(app.staticTexts["reader.reading"].exists)
        XCTAssertEqual(app.staticTexts["reader.pageCounter"].label,"2 / 2")
    }

    @MainActor
    /// Wait for the actual image and preview state, rather than sending a tap
    /// to a disabled toolbar item during sheet presentation/re-rendering.
    private func prepareRotation(_ app: XCUIApplication, direction: String, previewDegrees: Int) {
        let preview = app.descendants(matching: .any)["rotation.preview"].firstMatch
        let button = app.buttons["rotation.\(direction)"]
        let save = app.buttons["rotation.save"]
        let actionable = NSPredicate(format: "exists == true AND enabled == true AND hittable == true")
        expectation(for: actionable, evaluatedWith: button)
        expectation(for: NSPredicate(format: "label == %@", "书页预览，顺时针旋转 0 度"), evaluatedWith: preview)
        waitForExpectations(timeout: 15)
        XCTAssertFalse(save.isEnabled, "An unchanged page must not be saved.")
        button.tap()
        expectation(for: NSPredicate(format: "label == %@", "书页预览，顺时针旋转 \(previewDegrees) 度"), evaluatedWith: preview)
        expectation(for: actionable, evaluatedWith: save)
        waitForExpectations(timeout: 15)
        XCTAssertTrue(save.isEnabled && save.isHittable, "Save must be actionable after the actual preview changes.")
    }

    @MainActor
    func testVoluntaryVocabularyFavoriteAndParentReadingView() throws {
        continueAfterFailure=false
        XCUIDevice.shared.orientation = .portrait
        let app=XCUIApplication()
        app.launchArguments=["--ui-testing","--reset-library"]
        app.launch()
        let window=app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout:10))
        if window.frame.width >= window.frame.height { XCUIDevice.shared.orientation = .landscapeLeft }
        XCUIDevice.shared.orientation = .portrait
        let portraitWindow=NSPredicate { object,_ in
            guard let window=object as? XCUIElement,window.exists else{return false}
            return window.frame.height > window.frame.width
        }
        expectation(for:portraitWindow,evaluatedWith:window)
        waitForExpectations(timeout:15)
        XCTAssertGreaterThan(window.frame.height,window.frame.width)
        let sample=app.buttons["library.sample"]
        XCTAssertTrue(sample.waitForExistence(timeout:10))
        if !sample.isHittable{app.swipeUp()}
        sample.tap()
        let squirrel=app.buttons["squirrel"].firstMatch
        XCTAssertTrue(squirrel.waitForExistence(timeout:40))
        let readyWord=NSPredicate { object,_ in
            guard let word=object as? XCUIElement,word.exists,word.isHittable else{return false}
            return word.frame.width > word.frame.height && window.frame.contains(word.frame)
        }
        expectation(for:readyWord,evaluatedWith:squirrel)
        waitForExpectations(timeout:10)
        squirrel.tap()
        let selected=app.staticTexts["reader.selectedWord"]
        XCTAssertTrue(selected.waitForExistence(timeout:5),app.debugDescription)
        XCTAssertEqual(selected.label,"squirrel")
        let captureButton=app.buttons["reader.captureVocabulary"]
        XCTAssertTrue(captureButton.isHittable)
        captureButton.tap()
        let selection=app.textFields["vocabulary.selection"]
        XCTAssertTrue(selection.waitForExistence(timeout:10))
        XCTAssertEqual(selection.value as? String,"squirrel")
        let save=app.buttons["vocabulary.save"]
        for _ in 0..<3 where !save.isHittable{app.swipeUp()}
        XCTAssertTrue(save.isHittable)
        capture("vocabulary-capture",app)
        save.tap()
        XCTAssertTrue(app.staticTexts["vocabulary.saved"].waitForExistence(timeout:10))
        app.buttons["vocabulary.done"].tap()
        XCTAssertTrue(app.buttons["reader.back"].waitForExistence(timeout:10))
        app.buttons["reader.back"].tap()
        let forest=app.buttons["library.learning"]
        XCTAssertTrue(forest.waitForExistence(timeout:10))
        forest.tap()
        let card=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "learning.card.")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout:10))
        XCTAssertTrue(card.isHittable)
        card.tap()
        let favorite=app.buttons["learning.favorite"]
        for _ in 0..<4 where !favorite.isHittable{app.swipeUp()}
        XCTAssertTrue(favorite.isHittable)
        favorite.tap()
        expectation(for:NSPredicate(format:"label CONTAINS %@", "取消喜欢"),evaluatedWith:favorite)
        waitForExpectations(timeout:5)
        let review=app.buttons["learning.againSoon"]
        for _ in 0..<4 where !review.isHittable{app.swipeUp()}
        XCTAssertTrue(review.isHittable)
        review.tap()
        XCTAssertTrue(app.staticTexts["learning.feedback"].waitForExistence(timeout:5))
        capture("forest-vocabulary",app)
        app.buttons["learning.cardDone"].tap()
        let mode=app.segmentedControls["learning.mode"]
        XCTAssertTrue(mode.waitForExistence(timeout:10))
        mode.buttons["喜欢"].tap()
        XCTAssertTrue(card.waitForExistence(timeout:5))
        mode.buttons["共读"].tap()
        XCTAssertTrue(card.waitForExistence(timeout:5))
        capture("forest-family",app)
        app.buttons["learning.done"].tap()
    }

    @MainActor
    private func waitForPlaybackToSettle(_ stopControl: XCUIElement) {
        let finished = NSPredicate(format: "exists == false")
        expectation(for: finished, evaluatedWith: stopControl)
        waitForExpectations(timeout: 40)
    }

    @MainActor
    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
