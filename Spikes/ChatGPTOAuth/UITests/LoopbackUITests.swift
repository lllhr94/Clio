import XCTest

final class LoopbackUITests: XCTestCase {
    func testSafariReturnsToTheDevelopmentPage() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["测试本机 Safari 回调"].tap()
        XCTAssertTrue(app.staticTexts["本机 Safari 回调成功"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["测试本机 Safari 回调"].isEnabled)
    }
}
