import XCTest

final class SmokeTests: XCTestCase {
    @MainActor func testEveryTabOpens() {
        let app = XCUIApplication()
        app.launch()
        for name in ["Play", "Practice", "Journey"] {
            let tab = app.tabBars.buttons[name].firstMatch
            // Long waits: a simulator that has just started on GitHub is very slow.
            XCTAssertTrue(tab.waitForExistence(timeout: 120), "There is no \(name) tab")
            tab.tap()
            XCTAssertTrue(tab.wait(for: \.isSelected, toEqual: true, timeout: 30), "\(name) did not open")
            shot(name)
        }
    }
}

extension XCTestCase {
    /// Attaches a picture of the screen, kept even when the test passes. CI saves it as `<name>.png`.
    @MainActor func shot(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}
