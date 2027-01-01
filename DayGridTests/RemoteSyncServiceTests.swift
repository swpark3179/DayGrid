import DayGridCore
import Foundation
import SwiftData
import Testing
@testable import DayGrid

private let seoul = TimeZone(identifier: "Asia/Seoul")!
private let itemID = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
private let workID = UUID(uuidString: "D4A9C0E1-1F2B-4C3D-8E00-000000000002")!

@MainActor
private func makeContainer() throws -> ModelContainer {
    let schema = AppModelContainer.schema
    let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    return try ModelContainer(for: schema, configurations: [configuration])
}

// MARK: - 변경 반영

/// 서버의 `apply`(model.ts)와 앱이 같은 결과를 내는지. 서버 테스트(`apply_test.ts`)와 같은 사례 파일을 읽는다.
@MainActor
struct RemoteCommandTests {
    struct Case: Decodable, Sendable, CustomTestStringConvertible {
        let name: String
        let item: RemoteItem?
        let command: RemoteCommand
        let expected: RemoteItem?
        var testDescription: String { name }
    }

    nonisolated static let cases: [Case] = {
        // 시뮬레이터는 Mac의 파일을 읽을 수 있으므로 저장소의 파일을 바로 읽는다.
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appending(path: "supabase/tests/fixtures/apply_cases.json")
        return (try? JSONDecoder().decode([Case].self, from: Data(contentsOf: url))) ?? []
    }()

    @Test func casesAreLoaded() {
        #expect(Self.cases.count > 15)
    }

    @Test(arguments: cases)
    func matchesTheServer(_ entry: Case) throws {
        let container = try makeContainer()
        let context = container.mainContext
        context.insert(ItemCategory(id: workID, name: "업무", colorHex: "#E8590C", sortOrder: 1))
        if let before = entry.item {
            insert(before, into: context)
        }
        try context.save()

        let results = try RemoteCommandApplier(context: context, timeZone: seoul).apply([entry.command])
        try context.save()

        let items = try context.fetch(FetchDescriptor<Item>())
        #expect(results.map(\.status) == [entry.expected == nil ? .notFound : .applied])
        #expect(items.first?.remoteItem(in: seoul) == entry.expected)
        #expect(items.count == (entry.expected == nil ? 0 : 1))

        // 결과를 알리지 못해 같은 변경이 다시 와도 달라지지 않는다.
        let again = try RemoteCommandApplier(context: context, timeZone: seoul).apply([entry.command])
        #expect(again == results)
        #expect(try context.fetch(FetchDescriptor<Item>()).first?.remoteItem(in: seoul) == entry.expected)
    }

    private func insert(_ remote: RemoteItem, into context: ModelContext) {
        let item = Item(title: remote.title, isTask: remote.isTask)
        item.id = remote.id
        item.body = remote.body
        item.reminderMask = ReminderOption.mask(of: remote.reminders)
        item.inboxOrder = remote.inboxOrder
        context.insert(item)
        if let schedule = remote.schedule {
            if let dates = schedule.dates(in: seoul) {
                item.scheduleTimed(start: dates.start, end: dates.end, timeZone: seoul)
            } else {
                item.scheduleAllDay(from: schedule.startDay, through: schedule.endDay)
            }
        } else if let hint = remote.hint?.hint {
            item.isAllDay = hint.isAllDay
            item.hintDayCount = hint.dayCount
            item.hintStartMinute = hint.startMinute
            item.hintDurationMinutes = hint.durationMinutes
        }
        item.completedAt = remote.completedAt
        item.cancelledAt = remote.cancelledAt
        if let id = remote.categoryID {
            item.category = try? context.fetch(FetchDescriptor<ItemCategory>(predicate: #Predicate { $0.id == id })).first
        }
        // 사례의 변경은 2026-10-20에 요청한 것이다. 그보다 먼저 고친 일정으로 둔다.
        item.updatedAt = Date(timeIntervalSince1970: 1_792_000_000)
    }
}

// MARK: - 동기화

/// 서버 흉내. 받은 요청을 적고, 정해 둔 응답을 차례로 준다.
private actor FakeServer {
    struct Request: Sendable {
        let method: String
        let url: String
        let authorization: String?
        let body: Data?
    }

    enum Reply: Sendable {
        case commands(String)
        case status(Int, String)
        case offline
    }

    private(set) var requests: [Request] = []
    private var replies: [Reply]

    init(_ replies: [Reply] = []) {
        self.replies = replies
    }

    func enqueue(_ more: Reply...) {
        replies += more
    }

    var methods: [String] { requests.map(\.method) }

    /// 마지막으로 받은 본문
    func lastBody() throws -> UploadedBody {
        let data = try #require(requests.last { $0.body != nil }?.body)
        return try JSONDecoder().decode(UploadedBody.self, from: data)
    }

    func respond(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(Request(
            method: request.httpMethod ?? "",
            url: request.url?.absoluteString ?? "",
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            body: request.httpBody
        ))
        let reply = replies.isEmpty ? .commands("") : replies.removeFirst()
        func make(_ status: Int, _ body: String) -> (Data, URLResponse) {
            (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        switch reply {
        case .commands(let list): return make(200, #"{"commands": [\#(list)]}"#)
        case .status(let status, let body): return make(status, body)
        case .offline: throw URLError(.notConnectedToInternet)
        }
    }
}

private struct UploadedBody: Decodable, Sendable {
    let time_zone: String
    let items: [RemoteItem]
    let results: [RemoteResult]
}

@MainActor
struct RemoteSyncServiceTests {
    private let container: ModelContainer
    private let defaults: UserDefaults
    private let server = FakeServer()
    private let key = String(repeating: "k", count: 40)
    private let keyBox = KeyBox()
    private let clock = TestClock()

    private var context: ModelContext { container.mainContext }

    private final class KeyBox {
        var key: String?
    }

    private final class TestClock {
        /// 2026-10-20 10:00(서울)
        var now = Date(timeIntervalSince1970: 1_792_458_000)
    }

    init() throws {
        container = try makeContainer()
        defaults = try #require(UserDefaults(suiteName: "RemoteSyncServiceTests.\(UUID().uuidString)"))
    }

    private func makeService() -> RemoteSyncService {
        let server = server, keyBox = keyBox, clock = clock
        let service = RemoteSyncService(
            defaults: defaults,
            keyStore: RemoteKeyStore(read: { keyBox.key }, write: { keyBox.key = $0; return true }),
            now: { clock.now },
            send: { try await server.respond($0) }
        )
        service.container = container
        return service
    }

    private func connected() async -> RemoteSyncService {
        let service = makeService()
        await service.connect(address: "https://example.test/daygrid/mcp", key: " \(key)\n")
        return service
    }

    private func create(_ seq: Int, title: String, at time: String = "2026-10-20T01:00:00.000Z") -> String {
        """
        {"seq": \(seq), "item_id": "\(UUID())", "kind": "create", "title": "\(title)", "created_at": "\(time)",
         "payload": {"title": "\(title)", "body": null, "is_task": true, "category_id": null, "schedule": null, "reminders": []}}
        """
    }

    private func rename(_ seq: Int, to title: String, at time: String) -> String {
        """
        {"seq": \(seq), "item_id": "\(itemID)", "kind": "update", "title": "회의", "created_at": "\(time)", "payload": {"title": "\(title)"}}
        """
    }

    private func insertMeeting(updatedAt: Date) throws -> Item {
        let item = Item(title: "회의")
        item.id = itemID
        context.insert(item)
        item.scheduleAllDay(from: LocalDate(year: 2026, month: 10, day: 20)!, through: LocalDate(year: 2026, month: 10, day: 20)!)
        item.updatedAt = updatedAt
        try context.save()
        return item
    }

    private func titles() throws -> [String] {
        try context.fetch(FetchDescriptor<Item>(sortBy: [SortDescriptor(\.title)])).map(\.title)
    }

    // MARK: 연결

    @Test func connectChecksTheKeyThenUploads() async throws {
        _ = try insertMeeting(updatedAt: clock.now)
        let service = await connected()
        #expect(service.isEnabled)
        #expect(service.failure == nil)
        #expect(service.lastSync == clock.now)
        #expect(keyBox.key == key)
        let requests = await server.requests
        #expect(requests.map(\.method) == ["GET", "GET", "POST"])
        #expect(requests.allSatisfy { $0.url == "https://example.test/daygrid/sync" && $0.authorization == "Bearer \(key)" })
        let body = try await server.lastBody()
        #expect(body.items.map(\.title) == ["회의"])
        #expect(body.time_zone == TimeZone.current.identifier)

        // 앱을 다시 열어도 연결돼 있다. 키는 설정에 적지 않는다.
        #expect(makeService().isEnabled)
        #expect(!defaults.dictionaryRepresentation().values.contains { "\($0)".contains(key) })
    }

    @Test func connectFailuresLeaveItOff() async {
        let service = makeService()
        await service.connect(address: "http://example.test", key: key)
        #expect(service.failure == .invalidURL)
        await service.connect(address: "https://example.test/daygrid", key: "짧은 키")
        #expect(service.failure == .keyTooShort)
        #expect(await server.requests.isEmpty)

        await server.enqueue(.status(401, #"{"error": "unauthorized"}"#), .offline, .status(200, "<html>"))
        for expected in [RemoteSyncFailure.keyRejected, .network, .unexpectedResponse] {
            await service.connect(address: "https://example.test/daygrid", key: key)
            #expect(service.failure == expected)
        }
        #expect(!service.isEnabled)
        #expect(keyBox.key == nil)
        await service.sync()
        #expect(await server.requests.count == 3, "연결하지 않았으면 통신하지 않는다")
    }

    @Test func testRunsNeverConnect() async {
        let service = makeService()
        service.isAllowed = false
        await service.connect(address: "https://example.test/daygrid", key: key)
        #expect(service.failure == .testRun)
        #expect(await server.requests.isEmpty)
    }

    @Test func disconnect() async {
        let service = await connected()
        await server.enqueue(.offline)
        await service.disconnect(erasing: true)
        #expect(service.isEnabled, "사본을 지우지 못하면 다시 해 볼 수 있게 연결을 남긴다")
        #expect(service.failure == .network)

        await service.disconnect(erasing: true)
        #expect(!service.isEnabled)
        #expect(keyBox.key == nil)
        #expect(await server.methods.last == "DELETE")
        #expect(service.serverURL != nil, "다시 연결할 때 주소를 또 적지 않게 한다")
    }

    // MARK: 주고받기

    @Test func appliesChangesAndReportsThem() async throws {
        let service = await connected()
        await server.enqueue(.commands(create(1, title: "치과")))
        await service.sync()
        #expect(try titles() == ["치과"])
        let body = try await server.lastBody()
        #expect(body.items.map(\.title) == ["치과"])
        #expect(body.results == [RemoteResult(seq: 1, status: .applied)])
    }

    @Test func appliesChangesThatArriveDuringTheUpload() async throws {
        let service = await connected()
        // GET은 비었고, 첫 번째 올리기의 응답에 새 변경이 있다.
        await server.enqueue(.commands(create(1, title: "가")), .commands(create(2, title: "나")))
        await service.sync()
        #expect(try titles() == ["가", "나"])
        #expect(try await server.lastBody().results == [RemoteResult(seq: 2, status: .applied)])
    }

    /// 올리지 못하면 반영한 것은 두고, 다음에 결과만 다시 알린다.
    @Test func retriesTheReportAfterAFailedUpload() async throws {
        let service = await connected()
        await server.enqueue(.commands(create(1, title: "치과")), .offline)
        await service.sync()
        #expect(service.failure == .network)
        #expect(try titles() == ["치과"])

        // 앱이 꺼졌다 켜져도 결과를 잊지 않는다. 그 사이 사용자가 지웠으면 되살리지 않는다.
        try context.fetch(FetchDescriptor<Item>()).forEach(context.delete)
        try context.save()
        let restarted = makeService()
        await server.enqueue(.commands(create(1, title: "치과")))
        await restarted.sync()
        #expect(restarted.failure == nil)
        #expect(try titles().isEmpty)
        #expect(try await server.lastBody().results == [RemoteResult(seq: 1, status: .applied)])
    }

    @Test func keepsWhatTheUserChangedLater() async throws {
        let item = try insertMeeting(updatedAt: clock.now)
        let service = await connected()
        // 앱에서 고친 10:00(서울, 01:00Z)보다 1초 먼저 요청한 변경
        await server.enqueue(.commands(rename(1, to: "바꾼 제목", at: "2026-10-20T00:59:59.000Z")))
        await service.sync()
        #expect(item.title == "회의")
        #expect(service.problems == [RemoteProblem(seq: 1, title: "회의", status: .conflict)])
        #expect(try await server.lastBody().results == [RemoteResult(seq: 1, status: .conflict)])
    }

    /// 반영한 시각이 아니라 요청한 시각과 견준다. 동기화가 늦게 끝나도 이어진 변경이 충돌이 되지 않는다.
    @Test func followUpChangesAreNotConflicts() async throws {
        let item = try insertMeeting(updatedAt: clock.now.addingTimeInterval(-3600))
        let service = await connected()
        await server.enqueue(.commands(rename(1, to: "하나", at: "2026-10-20T01:00:00.000Z")))
        await service.sync()
        await server.enqueue(.commands(rename(2, to: "둘", at: "2026-10-20T01:00:01.000Z")))
        await service.sync()
        #expect(item.title == "둘")
        #expect(service.problems.isEmpty)
    }

    @Test func invalidAndMissingChangesAreReported() async throws {
        let service = await connected()
        let unknown = #"{"seq": 1, "item_id": "\#(itemID)", "kind": "delete", "title": "회의", "created_at": "2026-10-20T01:00:00.000Z", "payload": {}}"#
        await server.enqueue(.commands([unknown, rename(2, to: "새 제목", at: "2026-10-20T01:00:00.000Z"), create(3, title: " ")].joined(separator: ",")))
        await service.sync()
        #expect(try await server.lastBody().results.map(\.status) == [.notFound, .notFound, .invalid])
        #expect(try titles().isEmpty)
        #expect(service.problems.map(\.seq) == [3, 2, 1])
    }

    @Test func savesWithoutChangesStayQuiet() async throws {
        let item = try insertMeeting(updatedAt: clock.now)
        let service = await connected()
        let before = await server.requests.count
        await service.sync(onlyIfChanged: true)
        #expect(await server.requests.count == before)

        // 앱을 열 때는 받기만 하고, 바뀐 것이 없으면 올리지 않는다.
        await service.sync()
        #expect(await server.methods.suffix(from: before) == ["GET"])

        item.title = "바꾼 회의"
        await service.sync(onlyIfChanged: true)
        #expect(await server.methods.last == "POST")
        #expect(try await server.lastBody().items.map(\.title) == ["바꾼 회의"])

        // 한 시간이 지나면 그대로여도 올린다.
        let count = await server.requests.count
        clock.now += RemoteSyncService.refreshInterval
        await service.sync()
        #expect(await server.methods.suffix(from: count) == ["GET", "POST"])
    }

    @Test func serverErrorsDoNotTouchTheApp() async throws {
        _ = try insertMeeting(updatedAt: clock.now)
        let service = await connected()
        await server.enqueue(.status(401, #"{"error": "unauthorized"}"#))
        await service.sync()
        #expect(service.failure == .keyRejected)
        #expect(service.isEnabled)
        #expect(try titles() == ["회의"])
        await service.sync()
        #expect(service.failure == nil)
    }

    // MARK: 올리는 내용

    @Test func snapshotCoversTheRange() throws {
        let today = LocalDate(year: 2026, month: 10, day: 20)!
        func add(_ title: String, _ offset: Int?, isTask: Bool = false, done: Bool = false) {
            let item = Item(title: title, isTask: isTask)
            context.insert(item)
            if let offset {
                item.scheduleAllDay(from: today.adding(days: offset), through: today.adding(days: offset))
            }
            if done {
                item.toggleCompletion()
            }
        }
        add("1 나중에", nil)
        add("2 석 달 전", -90)
        add("3 오래된 일정", -91)
        add("4 오래된 남은 할일", -400, isTask: true)
        add("5 오래된 끝낸 할일", -400, isTask: true, done: true)
        add("6 일 년 뒤", 365)
        add("7 먼 일정", 366)
        try context.save()
        let snapshot = try RemoteSnapshot.make(in: context, now: clock.now, timeZone: seoul)
        #expect(snapshot.items.map { String($0.title.prefix(1)) }.sorted() == ["1", "2", "4", "6"])
        #expect(snapshot.timeZone == "Asia/Seoul")
    }
}
