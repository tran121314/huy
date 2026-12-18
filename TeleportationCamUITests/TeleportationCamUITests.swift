import XCTest

final class TeleportationCamUITests: XCTestCase {
    func testMainTabsAndPrimaryControlsExist() throws {
        let app = XCUIApplication()
        app.launch()

        XCTAssertTrue(app.tabBars.buttons["Camera"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Ảnh nền"].exists)
        XCTAssertTrue(app.tabBars.buttons["Thư viện"].exists)
        XCTAssertTrue(app.tabBars.buttons["Cài đặt"].exists)

        XCTAssertTrue(app.buttons["Bật camera"].exists)
        XCTAssertTrue(app.buttons["Khóa ẩn ngay"].exists)

        app.tabBars.buttons["Ảnh nền"].tap()
        XCTAssertTrue(app.navigationBars["Quản lý ảnh nền"].waitForExistence(timeout: 3))

        app.tabBars.buttons["Thư viện"].tap()
        XCTAssertTrue(app.navigationBars["Video đã xuất"].waitForExistence(timeout: 3))

        app.tabBars.buttons["Cài đặt"].tap()
        XCTAssertTrue(app.navigationBars["Cài đặt"].waitForExistence(timeout: 3))
    }
}