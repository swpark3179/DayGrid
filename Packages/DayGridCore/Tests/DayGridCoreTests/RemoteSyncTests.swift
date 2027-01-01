import Foundation
import Testing
@testable import DayGridCore

private func day(_ year: Int, _ month: Int, _ day: Int) -> LocalDate {
    LocalDate(year: year, month: month, day: day)!
}

private let seoul = TimeZone(identifier: "Asia/Seoul")!
private let itemID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!

private func command(kind: String, payload: String) throws -> RemoteCommand {
    let json = """
    {"commands": [{"seq": 7, "item_id": "\(itemID)", "kind": "\(kind)", "payload": \(payload),
      "title": "회의", "created_at": "2026-10-20T01:00:00.250Z"}]}
    """
    return try #require(try RemoteCommand.decodeList(Data(json.utf8)).first)
}

private func object(_ value: some Encodable) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
}

@Suite("RemoteSync")
struct RemoteSyncTests {
    // MARK: 사본

    /// 서버는 없는 칸을 거절한다. 값이 없어도 null을 적어야 한다.
    @Test func emptyFieldsAreWrittenAsNull() throws {
        let item = try object(RemoteItem(id: itemID, title: "책 정리"))
        #expect(Set(item.keys) == [
            "id", "title", "body", "is_task", "category_id", "schedule", "hint",
            "completed_at", "cancelled_at", "reminders", "inbox_order",
        ])
        for key in ["body", "category_id", "schedule", "hint", "completed_at", "cancelled_at"] {
            #expect(item[key] is NSNull, "\(key)")
        }
        let schedule = try object(RemoteSchedule.allDay(from: day(2026, 10, 20), through: day(2026, 10, 21)))
        #expect(schedule["start_time"] is NSNull)
        #expect(schedule["end_time"] is NSNull)
        #expect(schedule["end_day"] as? String == "2026-10-21")
        let hint = try object(RemoteHint(ScheduleHint(dayCount: 3)))
        #expect(hint["start_time"] is NSNull)
        #expect(hint["day_count"] as? Int == 3)
    }

    @Test func itemRoundTrip() throws {
        let item = RemoteItem(
            id: itemID,
            title: "치과",
            body: "- 보험증",
            isTask: true,
            categoryID: UUID(),
            schedule: .timed(start: day(2026, 10, 23).date(hour: 23, minute: 30, in: seoul), end: day(2026, 10, 24).date(minute: 30, in: seoul), in: seoul),
            hint: RemoteHint(ScheduleHint(isAllDay: false, startMinute: 14 * 60, durationMinutes: 90)),
            completedAt: Date(timeIntervalSince1970: 1_792_458_000),
            cancelledAt: Date(timeIntervalSince1970: 1_792_458_060),
            reminders: ReminderOption.allCases,
            inboxOrder: -2.5
        )
        let decoded = try JSONDecoder().decode(RemoteItem.self, from: JSONEncoder().encode(item))
        #expect(decoded == item)
        let json = try object(item)
        #expect(json["reminders"] as? [String] == ["at_start", "10_min_before", "1_hour_before", "1_day_before", "same_day_9am", "previous_day_9am"])
        #expect((json["completed_at"] as? String)?.hasSuffix(".000Z") == true)
    }

    @Test func snapshotBody() throws {
        let category = RemoteCategory(id: UUID(), name: "업무", colorHex: "#E8590C", sortOrder: 1)
        let snapshot = RemoteSnapshot(timeZone: "Asia/Seoul", items: [RemoteItem(id: itemID, title: "가")], categories: [category])
        let data = try snapshot.body(results: [RemoteResult(seq: 3, status: .notFound)])
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["time_zone"] as? String == "Asia/Seoul")
        #expect((body["items"] as? [Any])?.count == 1)
        #expect((body["categories"] as? [[String: Any]])?.first?["color_hex"] as? String == "#E8590C")
        #expect((body["results"] as? [[String: Any]])?.first?["status"] as? String == "not_found")
    }

    @Test func coveredRange() {
        let today = day(2026, 10, 20)
        func includes(_ first: LocalDate, _ last: LocalDate? = nil, undone: Bool = false) -> Bool {
            RemoteSnapshot.includes(days: first...(last ?? first), isUndoneTask: undone, today: today)
        }
        #expect(RemoteSnapshot.includes(days: nil, isUndoneTask: false, today: today))
        #expect(includes(today.adding(days: -90)))
        #expect(!includes(today.adding(days: -91)))
        #expect(includes(today.adding(days: -200), today.adding(days: -90)))
        #expect(includes(today.adding(days: -500), undone: true))
        #expect(includes(today.adding(days: 365)))
        #expect(!includes(today.adding(days: 366)))
        #expect(!includes(today.adding(days: 366), undone: true))
    }

    // MARK: 시각

    @Test func timeText() {
        #expect(RemoteTime(text: "00:00")?.minute == 0)
        #expect(RemoteTime(text: "23:59")?.minute == 1439)
        #expect(RemoteTime(minute: 9 * 60 + 5)?.text == "09:05")
        for wrong in ["24:00", "9:00", "09:60", "09:00:00", "+9:00", "", "ab:cd"] {
            #expect(RemoteTime(text: wrong) == nil, "\(wrong)")
        }
        #expect(RemoteTime(minute: 1440) == nil)
    }

    @Test func timedScheduleUsesTheGivenTimeZone() throws {
        let start = day(2026, 10, 20).date(hour: 22, in: seoul)
        let schedule = RemoteSchedule.timed(start: start, end: start.addingTimeInterval(2 * 3600), in: seoul)
        #expect(schedule.startDay == day(2026, 10, 20))
        #expect(schedule.endDay == day(2026, 10, 21), "자정에 끝나면 끝 날은 다음 날 00:00이다")
        #expect(schedule.times?.end.text == "00:00")
        let dates = try #require(schedule.dates(in: seoul))
        #expect(dates.start == start)
        #expect(dates.end == start.addingTimeInterval(2 * 3600))
        #expect(RemoteSchedule.timed(start: start, end: start, in: TimeZone(identifier: "UTC")!).times?.start.text == "13:00")
        #expect(RemoteSchedule.allDay(from: day(2026, 10, 20), through: day(2026, 10, 20)).dates(in: seoul) == nil)
    }

    // MARK: 변경

    @Test func patchTellsMissingFromNull() throws {
        guard case .update(let patch) = try command(kind: "update", payload: #"{"title": "새 제목", "body": null}"#).change else {
            Issue.record("update여야 한다")
            return
        }
        #expect(patch.title == "새 제목")
        #expect(patch.body == .set(nil))
        #expect(patch.categoryID == .keep)
        #expect(patch.isTask == nil)
        #expect(patch.reminders == nil)
    }

    @Test func decodesEveryKind() throws {
        let create = try command(
            kind: "create",
            payload: #"{"title": "치과", "body": null, "is_task": true, "category_id": null, "schedule": null, "reminders": ["at_start"]}"#
        )
        #expect(create.seq == 7)
        #expect(create.itemID == itemID)
        #expect(abs(create.createdAt.timeIntervalSince1970 - 1_792_458_000.25) < 0.001)
        #expect(create.change == .create(.init(title: "치과", isTask: true, reminders: [.atStart])))
        #expect(try command(kind: "reschedule", payload: #"{"schedule": null}"#).change == .reschedule(nil))
        #expect(try command(kind: "set_status", payload: #"{"status": "cancelled"}"#).change == .setStatus(.cancelled))
    }

    @Test(arguments: [
        ("delete", "{}"),
        ("set_status", #"{"status": "archived"}"#),
        ("reschedule", "{}"),
        ("reschedule", #"{"schedule": {"start_day": "2026-10-20", "end_day": "2026-10-19", "start_time": null, "end_time": null}}"#),
        ("reschedule", #"{"schedule": {"start_day": "2026-10-20", "end_day": "2026-10-20", "start_time": "10:00", "end_time": null}}"#),
        ("reschedule", #"{"schedule": {"start_day": "2026-02-30", "end_day": "2026-03-01", "start_time": null, "end_time": null}}"#),
        ("update", #"{"reminders": ["every_minute"]}"#),
        ("create", #"{"title": "칸이 모자람"}"#),
    ])
    func unknownChangesDoNotBreakTheList(kind: String, payload: String) throws {
        #expect(try command(kind: kind, payload: payload).change == .unsupported)
    }

    // MARK: 서버

    @Test func baseURL() {
        let base = "https://example.supabase.co/functions/v1/daygrid"
        for text in [base, base + "/", base + "/mcp", base + "/sync", "  \(base)/mcp/\n", "HTTPS://example.supabase.co/functions/v1/daygrid?x=1#y"] {
            #expect(RemoteServer.baseURL(from: text)?.absoluteString == base, "\(text)")
        }
        #expect(RemoteServer.baseURL(from: "https://example.com:8443/")?.absoluteString == "https://example.com:8443")
        for wrong in ["", "http://example.com/daygrid", "example.com/daygrid", "https://", "https://key@example.com/daygrid", "안녕"] {
            #expect(RemoteServer.baseURL(from: wrong) == nil, "\(wrong)")
        }
    }

    @Test func generatedKeysAreLongAndDifferent() {
        let key = RemoteServer.makeKey()
        #expect(key.count == 64)
        #expect(key.allSatisfy { $0.isHexDigit })
        #expect(key != RemoteServer.makeKey())
    }

    @Test func failuresFromResponses() {
        func failure(_ status: Int, _ body: String = "") -> RemoteSyncFailure? {
            RemoteSyncFailure(status: status, body: Data(body.utf8))
        }
        #expect(failure(200) == nil)
        #expect(failure(401, #"{"error":"unauthorized"}"#) == .keyRejected)
        #expect(failure(503, #"{"error":"server key is not configured (at least 32 characters)"}"#) == .keyMissingOnServer)
        #expect(failure(503, "upstream") == .server(status: 503))
        #expect(failure(400, #"{"error":"items.0.title: too long"}"#) == .rejected(message: "items.0.title: too long"))
        #expect(failure(404) == .wrongAddress)
        #expect(failure(413) == .tooLarge)
        #expect(failure(540) == .paused)
        #expect(failure(500) == .server(status: 500))
    }

    /// 서버 테스트, 앱 테스트와 같이 쓰는 사례(`supabase/tests/fixtures/apply_cases.json`)를 모두 읽을 수 있는지
    @Test func readsTheSharedCases() throws {
        struct Case: Decodable {
            let name: String
            let item: RemoteItem?
            let command: RemoteCommand
            let expected: RemoteItem?
        }
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("supabase/tests/fixtures/apply_cases.json"))
        let cases = try JSONDecoder().decode([Case].self, from: data)
        #expect(cases.count > 15)
        for entry in cases {
            #expect(entry.command.change != .unsupported, "\(entry.name)")
        }
    }
}
