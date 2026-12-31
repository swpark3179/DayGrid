import Foundation
import Testing
@testable import DayGridCore

@Suite("PendingTasks")
struct PendingTasksTests {
    /// 2026-10-19(월)
    private let today = LocalDate(year: 2026, month: 10, day: 19)!

    private func uuid(_ number: Int) -> UUID {
        UUID(uuidString: "00000000-0000-0000-0000-" + String(repeating: "0", count: 12 - String(number).count) + String(number))!
    }

    private func task(_ id: Int, _ start: Int, _ end: Int? = nil, isTask: Bool = true, isCancelled: Bool = false) -> CalendarEntry {
        .allDay(id: uuid(id), from: today.adding(days: start), through: today.adding(days: end ?? start), isTask: isTask, isCancelled: isCancelled)
    }

    private func timedTask(_ id: Int, _ offset: Int, minute: Int) -> CalendarEntry {
        let day = today.adding(days: offset)
        return CalendarEntry(id: uuid(id), startDay: day, endDay: day, isAllDay: false, startMinute: minute, isTask: true)
    }

    @Test func splitsOverdueAndToday() {
        let pending = PendingTasks.make(entries: [task(1, 1), task(2, 0), task(3, -1), task(4, -5)], today: today)
        #expect(pending.overdue.map(\.id) == [uuid(4), uuid(3)], "오래된 것부터, 내일 할일은 넣지 않는다")
        #expect(pending.overdue.map(\.state) == [.overdue(days: 5), .overdue(days: 1)])
        #expect(pending.today.map(\.id) == [uuid(2)])
        #expect(pending.count == 3)
    }

    @Test func eventsAndCancelledTasksAreNotPending() {
        let pending = PendingTasks.make(entries: [task(1, -1, isTask: false), task(2, -1, isCancelled: true)], today: today)
        #expect(pending.isEmpty)
    }

    @Test func rangeTasksAreTodayUntilTheirLastDayPasses() {
        #expect(PendingTasks.state(of: task(1, -2, 3), today: today) == .today)
        #expect(PendingTasks.state(of: task(1, -2, 0), today: today) == .today)
        #expect(PendingTasks.state(of: task(1, -4, -2), today: today) == .overdue(days: 2))
        #expect(PendingTasks.state(of: task(1, 1, 3), today: today) == nil)

        let pending = PendingTasks.make(entries: [task(1, -2, 3), task(2, -4, -2)], today: today)
        #expect(pending.today.first?.agendaRow == DayAgenda.Row(id: uuid(1), dayNumber: 3, totalDays: 6))
        #expect(pending.overdue.first?.agendaRow == DayAgenda.Row(id: uuid(2), dayNumber: 3, totalDays: 3))
    }

    @Test func todayStartsWithAllDayThenByTime() {
        let entries = [timedTask(1, 0, minute: 900), timedTask(2, 0, minute: 540), task(3, 0)]
        #expect(PendingTasks.make(entries: entries, today: today).today.map(\.id) == [uuid(3), uuid(2), uuid(1)])
        #expect(PendingTasks.make(entries: entries.reversed(), today: today) == PendingTasks.make(entries: entries, today: today))
    }

    @Test func countMatchesTheAppIconBadge() {
        let entries = [task(1, -9, -7), task(2, -2, 4), task(3, 0), timedTask(4, 0, minute: 0), task(5, 1), task(6, 2, 5)]
        #expect(PendingTasks.make(entries: entries, today: today).count
            == TaskBadge.count(on: today, undoneTaskDays: entries.map(\.startDay)))
    }

    @Test func koreanTexts() {
        #expect(PendingTasks.make(entries: [task(1, -1), task(2, -3), task(3, 0)], today: today).bannerText == "남은 할일 3 · 지난 할일 2")
        #expect(PendingTasks.make(entries: [task(1, 0)], today: today).bannerText == "남은 할일 1")
        #expect(PendingTasks.State.overdue(days: 2).koreanText == "2일 지남")
        #expect(PendingTasks.State.today.koreanText == "오늘까지 남음")
    }
}
