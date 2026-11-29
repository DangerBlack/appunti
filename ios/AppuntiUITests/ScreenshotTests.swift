import XCTest

/// Takes the screenshots used to review the UI (and later for the App Store listing).
/// Language: TEST_RUNNER_SCREEN_LANG (en / it). Appearance is set on the simulator by CI.
final class ScreenshotTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(_ arg: String) -> XCUIApplication {
        let app = XCUIApplication()
        let lang = ProcessInfo.processInfo.environment["SCREEN_LANG"] ?? "en"
        app.launchArguments = [arg, "-AppleLanguages", "(\(lang))", "-AppleLocale", lang == "it" ? "it_IT" : "en_US"]
        app.launch()
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func testScreens() {
        var app = launch("-demoEmpty")
        sleep(2)
        shot(app, "1-first-launch")
        app.terminate()

        app = launch("-demoDownloading")
        sleep(2)
        shot(app, "1b-downloading")
        app.terminate()

        app = launch("-demo")
        let partial = app.descendants(matching: .any)["lecture-20261127-103000"]
        XCTAssertTrue(partial.waitForExistence(timeout: 10))
        shot(app, "2-home")
        partial.tap()
        sleep(2)
        shot(app, "3-lecture-to-transcribe")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let done = app.descendants(matching: .any)["lecture-20261124-091500"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        sleep(2)
        shot(app, "4-lecture-transcribed")
        app.swipeUp()
        sleep(1)
        shot(app, "5-lecture-transcribed-bottom")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let about = app.buttons["about"]
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        about.tap()
        sleep(2)
        shot(app, "7-about")
        app.terminate()

        app = launch("-demoRecording")
        sleep(3)
        shot(app, "6-recording")
        app.terminate()
    }
}
