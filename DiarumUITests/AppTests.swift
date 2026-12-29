import XCTest

/// Uses the app the way a person would, against a real server filled by
/// Scripts/seed.go, and takes the preview pictures on the way.
///
/// Set TEST_RUNNER_DIARUM_SERVER to the server's address.
final class AppTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-lastServer", ""]
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// How many pixels left of the list items have the colour of the bullets
    /// or the empty checkboxes. Nothing but those is drawn there.
    private func markerPixels() -> Int {
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return 0 }
        let screen = app.windows.firstMatch.frame, scale = CGFloat(image.width) / screen.width
        let area = CGRect(x: 18, y: 270, width: 26, height: 125).applying(.init(scaleX: scale, y: scale))
        guard let part = image.cropping(to: area) else { return 0 }
        let count = part.width * part.height * 4
        let context = CGContext(data: nil, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: part.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        guard let pixels = context?.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        // Anything clearly darker than the paper.
        return stride(from: 0, to: count, by: 4).filter { pixels[$0 + 2] < 170 }.count
    }

    /// Time for pictures to appear and animations to end.
    private func settle(_ seconds: TimeInterval = 1.5) { Thread.sleep(forTimeInterval: seconds) }

    private func fill(_ field: XCUIElement, _ text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 10), "\(field)")
        field.tap()
        field.typeText(text)
    }

    private func type(_ text: String) { app.textViews["entry-text"].typeText(text) }

    func testWholeApp() throws {
        let server = try XCTUnwrap(ProcessInfo.processInfo.environment["DIARUM_SERVER"], "set TEST_RUNNER_DIARUM_SERVER")
        app.launch()

        // Signing in, first with a wrong password.
        XCTAssertTrue(app.buttons["sign-in"].waitForExistence(timeout: 30))
        shot("01-sign-in")
        fill(app.textFields["server"], server)
        fill(app.textFields["identity"], "demo")
        fill(app.secureTextFields["password"], "wrong\n")
        XCTAssertTrue(app.staticTexts["用户名或密码不对"].waitForExistence(timeout: 20))
        fill(app.secureTextFields["password"], "demo@1234\n")

        // The whole diary arrives by itself.
        let summit = app.buttons.containing(NSPredicate(format: "label CONTAINS '清晨六点出发'")).firstMatch
        XCTAssertTrue(summit.waitForExistence(timeout: 60))
        dismissPasswordPrompt()
        settle(5)
        shot("02-journal")

        // An entry with every kind of content.
        summit.tap()
        let text = app.textViews["entry-text"]
        XCTAssertTrue(text.waitForExistence(timeout: 10))
        settle(2.5)
        shot("03-entry")
        text.swipeUp()
        settle()
        shot("04-entry-formatting")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Writing today's entry.
        app.buttons["write-today"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 15))
        settle(1)
        shot("04-empty")
        type("# 傍晚散步\n")
        type("风很轻，沿着河边走了一圈。\n")
        type("[] 买橙子\n")
        type("给妈妈打电话\n\n")
        type("- 桂花开了\n遇到一只橘猫\n\n明天继续。")
        app.buttons["心情"].tap()
        app.buttons["😌"].tap()
        settle(1)
        shot("05-writing")
        app.buttons["完成"].tap()
        settle(1)
        shot("06-written")
        XCTAssertGreaterThan(markerPixels(), 200, "no checkboxes or bullets beside the text")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        settle(1)

        // Search works on the device.
        app.swipeDown()
        fill(app.searchFields.firstMatch, "草莓")
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS '阳台种的草莓'")).firstMatch.waitForExistence(timeout: 10))
        settle(1)
        shot("07-search")
        app.terminate()

        // Still signed in, with everything there, after a restart.
        app.launch()
        app.tabBars.buttons["日历"].tap()
        settle(3)
        shot("08-calendar")
        app.tabBars.buttons["照片"].tap()
        settle(3)
        shot("09-photos")
        app.scrollViews.buttons.element(boundBy: 1).tap()
        settle(3)
        shot("10-viewer")
        app.buttons["关闭"].tap()
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.staticTexts["已同步"].waitForExistence(timeout: 30))
        settle(1)
        shot("11-settings")
        app.terminate()

        // The same in the dark.
        app.launchArguments += ["-appearance", "dark"]
        app.launch()
        let entry = app.buttons.containing(NSPredicate(format: "label CONTAINS '清晨六点出发'")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 30))
        settle(3)
        shot("12-dark-journal")
        entry.tap()
        settle(2.5)
        shot("13-dark-entry")
    }

    /// Every palette, light and dark. Runs after testWholeApp, signed in.
    func testZPalettes() {
        app.launch()
        let entry = app.buttons.containing(NSPredicate(format: "label CONTAINS '清晨六点出发'")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 30), "needs the diary testWholeApp signed in to")
        for appearance in ["light", "dark"] {
            app.terminate()
            app.launchArguments = Array(app.launchArguments.prefix(6)) + ["-appearance", appearance]
            app.launch()
            for palette in ["sky", "mint", "grape", "sunny", "paper", "citrus"] {
                app.tabBars.buttons["设置"].tap()
                let choice = paletteChoice(palette)
                choice.tap()
                XCTAssertTrue(choice.isSelected)
                settle(0.7)
                shot("palette-\(palette)-\(appearance)-settings")
                app.tabBars.buttons["日记"].tap()
                settle(1)
                shot("palette-\(palette)-\(appearance)-journal")
                app.tabBars.buttons["日历"].tap()
                settle(1)
                shot("palette-\(palette)-\(appearance)-calendar")
            }
        }
        // The choice outlives the app.
        app.tabBars.buttons["设置"].tap()
        paletteChoice("grape").tap()
        settle(1)
        app.terminate()
        app.launch()
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(paletteChoice("grape").isSelected)
        shot("palette-kept")
    }

    /// Scrolls the settings to a palette.
    private func paletteChoice(_ palette: String) -> XCUIElement {
        let choice = app.buttons["palette-\(palette)"]
        for _ in 0..<4 where !(choice.exists && choice.isHittable) { app.swipeUp() }
        return choice
    }

    /// iOS may offer to save the password; that covers the app.
    private func dismissPasswordPrompt() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for owner in [app!, springboard] {
            for title in ["以后", "Not Now", "稍后再说"] where owner.buttons[title].waitForExistence(timeout: 1) {
                owner.buttons[title].tap()
                return
            }
        }
    }
}
