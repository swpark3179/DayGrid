import XCTest

/// 설정 → "Claude 연결 (MCP 서버)"(Phase 25). 연결 전 화면을 찍고, 동의를 받기 전에는 연결하지 않는지 본다(46).
/// UI 테스트에서는 서버에 연결하지 않는다(`RemoteSyncService.isAllowed`).
final class RemoteSyncUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testConnectAsksForConsent() throws {
        let app = launchApp()
        XCTAssertTrue(app.staticTexts["2026년 10월"].waitForExistence(timeout: 15))
        tabButton("설정", in: app).tap()
        XCTAssertTrue(app.navigationBars["설정"].waitForExistence(timeout: 5))
        let row = element("settings.remote", in: app).firstMatch
        scrollUntilVisible(row, in: app)
        row.tap()
        XCTAssertTrue(app.navigationBars["Claude 연결"].waitForExistence(timeout: 5))

        let connect = app.buttons["remote.connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 5))
        XCTAssertFalse(connect.isEnabled, "주소와 키를 넣기 전에는 연결할 수 없어야 한다")
        attachScreenshot(of: app, named: "46-claude-connection")

        let address = app.textFields["remote.url"]
        address.tap()
        address.typeText("https://example.com/daygrid")
        app.buttons["새 키 만들어 복사"].tap()
        XCTAssertTrue(app.buttons["복사했습니다"].waitForExistence(timeout: 5))
        XCTAssertTrue(connect.isEnabled)
        connect.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "보내기 전에 동의를 받아야 한다")
        XCTAssertTrue(labelContaining("example.com", in: alert).exists, "받는 서버가 보여야 한다")
        alert.buttons["동의하고 연결"].tap()
        XCTAssertTrue(
            labelContaining("이 실행에서는 서버에 연결하지 않습니다", in: app).waitForExistence(timeout: 5),
            "연결하지 못한 이유가 보여야 한다"
        )
    }
}
