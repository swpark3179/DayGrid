import XCTest

/// 오늘까지 남은 할일의 강조(사용자 요청 2026-12-31).
/// `-UITestPendingTasks`로 지난 할일 둘(10/17 서류 제출, 10/18 병원 전화)과 오늘 할일(장보기)을 넣는다.
/// 하루 한 번 뜨는 창은 `-pendingSheetShownDay`(마지막으로 띄운 날)로 띄우거나 막는다.
final class PendingTaskTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testPendingTasksCannotBeMissed() throws {
        let app = launchApp(extraArguments: ["-UITestPendingTasks", "-pendingSheetShownDay", "0"])

        // 그날 처음 열면 남은 할일 목록이 저절로 뜬다
        let sheetBar = app.navigationBars["남은 할일"]
        XCTAssertTrue(sheetBar.waitForExistence(timeout: 20), "남은 할일이 있으면 목록이 저절로 떠야 한다")
        let list = element("pending.list", in: app)
        XCTAssertTrue(labelContaining("2일 지남", in: list).waitForExistence(timeout: 5))
        XCTAssertTrue(list.buttons["서류 제출 오늘로 옮기기"].exists)
        attachScreenshot(of: app, named: "43-pending-sheet")
        app.buttons["닫기"].tap()
        XCTAssertTrue(sheetBar.waitForNonExistence(timeout: 5))

        // 닫아도 배너와 달력의 강조는 남는다
        let banner = app.buttons["pending.banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 5), "창을 닫아도 배너가 남아야 한다")
        XCTAssertTrue(banner.label.contains("남은 할일 3 · 지난 할일 2"), "지금: \(banner.label)")
        let bar = app.staticTexts["장보기"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "일정이 많은 날에도 남은 할일은 보여야 한다")
        XCTAssertEqual(bar.value as? String, "남은 할일")
        XCTAssertTrue(app.buttons["calendar.day.2026-10-17"].label.contains("남은 할일 있음"))
        XCTAssertFalse(app.buttons["calendar.day.2026-10-20"].label.contains("남은 할일"))
        attachScreenshot(of: app, named: "44-pending-calendar")

        // 하루 상세에서도 맨 위에 강조된다
        app.buttons["calendar.day.2026-10-17"].tap()
        let dayBar = app.navigationBars["10월 17일 (토)"]
        XCTAssertTrue(dayBar.waitForExistence(timeout: 5))
        let dayList = element("dayDetail.list", in: app)
        XCTAssertTrue(dayList.staticTexts["2일 지남"].waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "45-pending-day-detail")
        app.buttons["닫기"].tap()
        XCTAssertTrue(dayBar.waitForNonExistence(timeout: 5))

        // 배너로 목록을 열어 미루고, 되돌리고, 모두 정리한다
        banner.tap()
        XCTAssertTrue(sheetBar.waitForExistence(timeout: 5), "배너를 누르면 목록이 열려야 한다")
        let postpone = list.buttons["서류 제출 내일로 미루기"]
        XCTAssertTrue(postpone.waitForExistence(timeout: 5))
        postpone.tap()
        XCTAssertTrue(postpone.waitForNonExistence(timeout: 5), "내일로 미루면 목록에서 빠져야 한다")
        let undo = app.buttons["toast.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        undo.tap()
        XCTAssertTrue(postpone.waitForExistence(timeout: 5), "실행 취소하면 돌아와야 한다")
        postpone.tap()
        XCTAssertTrue(postpone.waitForNonExistence(timeout: 5))

        // 토스트가 목록 아래쪽을 가릴 수 있으므로 위에 있는 것부터 끝낸다
        for title in ["병원 전화", "장보기"] {
            let check = list.buttons["\(title) 완료로 표시"]
            XCTAssertTrue(check.waitForExistence(timeout: 5))
            check.tap()
            XCTAssertTrue(check.waitForNonExistence(timeout: 5), "완료하면 목록에서 빠져야 한다")
        }
        XCTAssertTrue(app.staticTexts["남은 할일 없음"].waitForExistence(timeout: 5))
        app.buttons["닫기"].tap()
        XCTAssertTrue(sheetBar.waitForNonExistence(timeout: 5))
        XCTAssertFalse(banner.exists, "모두 정리하면 배너가 사라져야 한다")
    }

    @MainActor
    func testTheSheetDoesNotReturnOnTheSameDay() throws {
        let app = launchApp(extraArguments: ["-UITestPendingTasks", "-pendingSheetShownDay", "20261019"])
        XCTAssertTrue(app.buttons["pending.banner"].waitForExistence(timeout: 15), "창을 띄우지 않는 날에도 배너는 있어야 한다")
        XCTAssertFalse(app.navigationBars["남은 할일"].waitForExistence(timeout: 3), "그날 이미 띄웠으면 다시 뜨지 않아야 한다")
    }
}
