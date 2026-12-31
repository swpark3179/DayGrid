import DayGridCore
import Foundation
import SwiftData
import Testing
@testable import DayGrid

/// 오늘까지 남은 할일(배너, 남은 할일 목록, 달력 강조). 앱 아이콘 배지와 같은 할일이어야 한다.
@MainActor
struct PendingTasksTests {
    let container: ModelContainer
    let seoul = TimeZone(secondsFromGMT: 9 * 3600)!
    /// 2026-10-19(월)
    let today = LocalDate(year: 2026, month: 10, day: 19)!

    var context: ModelContext { container.mainContext }

    init() throws {
        let schema = AppModelContainer.schema
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        container = try ModelContainer(for: schema, configurations: [configuration])
    }

    @discardableResult
    private func allDayTask(_ title: String, _ offset: Int, through endOffset: Int? = nil) -> Item {
        let item = Item(title: title, isTask: true)
        item.scheduleAllDay(from: today.adding(days: offset), through: today.adding(days: endOffset ?? offset))
        context.insert(item)
        return item
    }

    private func pending() throws -> PendingTasks {
        let items = try context.fetch(FetchDescriptor<Item>(predicate: Item.undoneDatedTaskPredicate))
        return Item.pendingTasks(in: items, on: today, timeZone: seoul)
    }

    @Test func matchesTheAppIconBadge() throws {
        let late = allDayTask("지난 할일", -2)
        allDayTask("진행 중인 기간 할일", -1, through: 2)
        allDayTask("내일 할일", 1)
        allDayTask("끝낸 할일", -1).toggleCompletion()
        allDayTask("취소한 할일", -1).toggleCancellation()
        context.insert(Item(title: "나중에 할일", isTask: true))
        let event = Item(title: "지난 일정")
        event.scheduleAllDay(from: today.adding(days: -1), through: today.adding(days: -1))
        context.insert(event)
        try context.save()

        let result = try pending()
        #expect(result.overdue.map(\.id) == [late.id])
        #expect(result.count == 2)
        let badgeDays = NotificationScheduler.badgeTaskDays(in: context, timeZone: seoul)
        #expect(result.count == TaskBadge.count(on: today, undoneTaskDays: badgeDays))

        #expect(late.pendingState(on: today, timeZone: seoul) == .overdue(days: 2))
        #expect(event.pendingState(on: today, timeZone: seoul) == nil)
        late.toggleCompletion()
        #expect(late.pendingState(on: today, timeZone: seoul) == nil)
        try context.save()
        #expect(try pending().count == 1)
    }

    @Test func postponingKeepsTheShape() throws {
        let allDay = allDayTask("하루", -3)
        allDay.postpone(to: today, timeZone: seoul)
        #expect(allDay.startDay == today)
        #expect(allDay.endDay == today)
        #expect(allDay.pendingState(on: today, timeZone: seoul) == .today)

        let range = allDayTask("사흘", -5, through: -3)
        range.postpone(to: today.adding(days: 1), timeZone: seoul)
        #expect(range.startDay == today.adding(days: 1))
        #expect(range.endDay == today.adding(days: 3))
        #expect(range.pendingState(on: today, timeZone: seoul) == nil, "내일로 미루면 남은 할일에서 빠진다")

        let timed = Item(title: "시간 할일", isTask: true)
        let start = today.adding(days: -1).date(hour: 15, in: seoul)
        timed.scheduleTimed(start: start, end: start.addingTimeInterval(1800), timeZone: seoul)
        context.insert(timed)
        timed.postpone(to: today.adding(days: 1), timeZone: seoul)
        #expect(timed.startDate == today.adding(days: 1).date(hour: 15, in: seoul))
        #expect(timed.endDate == timed.startDate?.addingTimeInterval(1800))
    }

    @Test func undoPutsTheTaskBack() throws {
        let item = allDayTask("서류", -2)
        try context.save()
        let snapshot = ItemSnapshot(item)
        item.postpone(to: today.adding(days: 1), timeZone: seoul)
        try context.save()
        #expect(try pending().isEmpty)
        snapshot.apply(to: item)
        try context.save()
        #expect(try pending().overdue.map(\.id) == [item.id])
    }

    @Test func theSheetShowsOnceADay() {
        #expect(AppSettings.showsPendingSheet(pendingCount: 1, today: today, shownDayKey: 0))
        #expect(AppSettings.showsPendingSheet(pendingCount: 1, today: today, shownDayKey: 20_261_018))
        #expect(!AppSettings.showsPendingSheet(pendingCount: 1, today: today, shownDayKey: 20_261_019))
        #expect(!AppSettings.showsPendingSheet(pendingCount: 0, today: today, shownDayKey: 0))
    }

    @Test func samplePendingTasks() throws {
        try DefaultCategories.insertIfNeeded(into: context)
        try SampleData.insertPendingTasks(into: context, today: today, timeZone: seoul)
        let result = try pending()
        #expect(result.overdue.map(\.state) == [.overdue(days: 2), .overdue(days: 1)])
        #expect(result.today.count == 1)
    }
}
