import Foundation

// Claude 연결용 중계 서버(`supabase/functions/daygrid`, docs/MCP.md)와 주고받는 값.
// 모양은 서버의 `model.ts`, `sync.ts`와 같아야 한다.
// 날짜는 yyyy-MM-dd, 시각은 HH:mm(앱의 시간대)로 보낸다. 서버는 없는 칸을 거절하므로 값이 없으면 null을 적는다.

/// 하루 안의 시각. "14:30"으로 주고받는다.
public struct RemoteTime: Hashable, Sendable {
    /// 자정부터 지난 분(0..<1440)
    public let minute: Int

    public init?(minute: Int) {
        guard (0..<24 * 60).contains(minute) else { return nil }
        self.minute = minute
    }

    /// "HH:mm"만 받는다.
    public init?(text: String) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts.allSatisfy({ $0.count == 2 && $0.utf8.allSatisfy { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) } }),
              let hour = Int(parts[0]), let minute = Int(parts[1]), hour < 24, minute < 60
        else { return nil }
        self.minute = hour * 60 + minute
    }

    public init(_ date: Date, in timeZone: TimeZone) {
        minute = LocalDate.minuteOfDay(date, in: timeZone)
    }

    public var text: String {
        let hour = minute / 60, rest = minute % 60
        return "\(hour < 10 ? "0" : "")\(hour):\(rest < 10 ? "0" : "")\(rest)"
    }
}

extension RemoteTime: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let time = RemoteTime(text: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected HH:mm")
        }
        self = time
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}

extension ReminderOption {
    /// 서버가 쓰는 이름(`model.ts`의 `REMINDERS`)
    public var remoteName: String {
        switch self {
        case .atStart: "at_start"
        case .tenMinutesBefore: "10_min_before"
        case .oneHourBefore: "1_hour_before"
        case .oneDayBefore: "1_day_before"
        case .sameDayMorning: "same_day_9am"
        case .previousDayMorning: "previous_day_9am"
        }
    }

    public init?(remoteName: String) {
        guard let option = Self.allCases.first(where: { $0.remoteName == remoteName }) else { return nil }
        self = option
    }
}

// MARK: - 사본

/// 일정의 날짜. 시각이 없으면 종일(끝 날 포함), 있으면 끝은 `endDay`의 `endTime`이다.
public struct RemoteSchedule: Hashable, Sendable {
    public let startDay: LocalDate
    public let endDay: LocalDate
    /// 시작과 끝. 종일이면 `nil`.
    public let times: Times?

    public struct Times: Hashable, Sendable {
        public let start: RemoteTime
        public let end: RemoteTime
    }

    public static func allDay(from start: LocalDate, through end: LocalDate) -> RemoteSchedule {
        RemoteSchedule(startDay: start, endDay: max(start, end), times: nil)
    }

    public static func timed(start: Date, end: Date, in timeZone: TimeZone) -> RemoteSchedule {
        let end = max(start, end)
        return RemoteSchedule(
            startDay: LocalDate(start, in: timeZone),
            endDay: LocalDate(end, in: timeZone),
            times: Times(start: RemoteTime(start, in: timeZone), end: RemoteTime(end, in: timeZone))
        )
    }

    /// 시간 일정의 실제 시각. 종일이면 `nil`.
    public func dates(in timeZone: TimeZone) -> (start: Date, end: Date)? {
        guard let times else { return nil }
        return (
            startDay.date(hour: times.start.minute / 60, minute: times.start.minute % 60, in: timeZone),
            endDay.date(hour: times.end.minute / 60, minute: times.end.minute % 60, in: timeZone)
        )
    }
}

extension RemoteSchedule: Codable {
    private enum CodingKeys: String, CodingKey {
        case startDay = "start_day"
        case endDay = "end_day"
        case startTime = "start_time"
        case endTime = "end_time"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        startDay = try container.decode(LocalDate.self, forKey: .startDay)
        endDay = try container.decode(LocalDate.self, forKey: .endDay)
        let start = try container.decodeIfPresent(RemoteTime.self, forKey: .startTime)
        let end = try container.decodeIfPresent(RemoteTime.self, forKey: .endTime)
        switch (start, end) {
        case (nil, nil): times = nil
        case (let start?, let end?): times = Times(start: start, end: end)
        default:
            throw DecodingError.dataCorruptedError(forKey: .endTime, in: container, debugDescription: "Only one of the times is given")
        }
        guard (startDay, times?.start.minute ?? 0) <= (endDay, times?.end.minute ?? 0) else {
            throw DecodingError.dataCorruptedError(forKey: .endDay, in: container, debugDescription: "The end is before the start")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(startDay, forKey: .startDay)
        try container.encode(endDay, forKey: .endDay)
        try container.encode(times?.start, forKey: .startTime)
        try container.encode(times?.end, forKey: .endTime)
    }
}

/// "나중에" 항목에 다시 날짜를 정할 때 쓸 모양(`ScheduleHint`).
public struct RemoteHint: Hashable, Sendable {
    public let hint: ScheduleHint

    public init(_ hint: ScheduleHint) {
        self.hint = hint
    }
}

extension RemoteHint: Codable {
    private enum CodingKeys: String, CodingKey {
        case dayCount = "day_count"
        case startTime = "start_time"
        case durationMinutes = "duration_minutes"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let start = try container.decodeIfPresent(RemoteTime.self, forKey: .startTime)
        hint = ScheduleHint(
            isAllDay: start == nil,
            dayCount: try container.decode(Int.self, forKey: .dayCount),
            startMinute: start?.minute ?? 9 * 60,
            durationMinutes: try container.decode(Int.self, forKey: .durationMinutes)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(hint.dayCount, forKey: .dayCount)
        try container.encode(hint.isAllDay ? nil : RemoteTime(minute: hint.startMinute), forKey: .startTime)
        try container.encode(hint.durationMinutes, forKey: .durationMinutes)
    }
}

/// 서버에 올리는 일정·할일 하나.
public struct RemoteItem: Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var body: String?
    public var isTask: Bool
    public var categoryID: UUID?
    /// 없으면 "나중에"
    public var schedule: RemoteSchedule?
    /// "나중에" 항목에만 둔다.
    public var hint: RemoteHint?
    public var completedAt: Date?
    public var cancelledAt: Date?
    public var reminders: [ReminderOption]
    public var inboxOrder: Double

    public init(
        id: UUID,
        title: String,
        body: String? = nil,
        isTask: Bool = false,
        categoryID: UUID? = nil,
        schedule: RemoteSchedule? = nil,
        hint: RemoteHint? = nil,
        completedAt: Date? = nil,
        cancelledAt: Date? = nil,
        reminders: [ReminderOption] = [],
        inboxOrder: Double = 0
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.isTask = isTask
        self.categoryID = categoryID
        self.schedule = schedule
        self.hint = hint
        self.completedAt = completedAt
        self.cancelledAt = cancelledAt
        self.reminders = reminders
        self.inboxOrder = inboxOrder
    }
}

extension RemoteItem: Codable {
    fileprivate enum CodingKeys: String, CodingKey {
        case id, title, body, schedule, hint, reminders
        case isTask = "is_task"
        case categoryID = "category_id"
        case completedAt = "completed_at"
        case cancelledAt = "cancelled_at"
        case inboxOrder = "inbox_order"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        isTask = try container.decode(Bool.self, forKey: .isTask)
        categoryID = try container.decodeIfPresent(UUID.self, forKey: .categoryID)
        schedule = try container.decodeIfPresent(RemoteSchedule.self, forKey: .schedule)
        hint = try container.decodeIfPresent(RemoteHint.self, forKey: .hint)
        completedAt = try container.decodeTimestampIfPresent(forKey: .completedAt)
        cancelledAt = try container.decodeTimestampIfPresent(forKey: .cancelledAt)
        reminders = try container.decodeReminders(forKey: .reminders)
        inboxOrder = try container.decode(Double.self, forKey: .inboxOrder)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(body, forKey: .body)
        try container.encode(isTask, forKey: .isTask)
        try container.encode(categoryID, forKey: .categoryID)
        try container.encode(schedule, forKey: .schedule)
        try container.encode(hint, forKey: .hint)
        try container.encode(completedAt.map(RemoteTimestamp.text), forKey: .completedAt)
        try container.encode(cancelledAt.map(RemoteTimestamp.text), forKey: .cancelledAt)
        try container.encode(reminders.map(\.remoteName), forKey: .reminders)
        try container.encode(inboxOrder, forKey: .inboxOrder)
    }
}

public struct RemoteCategory: Hashable, Sendable, Codable {
    public let id: UUID
    public let name: String
    public let colorHex: String
    public let sortOrder: Int

    private enum CodingKeys: String, CodingKey {
        case id, name
        case colorHex = "color_hex"
        case sortOrder = "sort_order"
    }

    public init(id: UUID, name: String, colorHex: String, sortOrder: Int) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.sortOrder = sortOrder
    }
}

/// 서버에 올리는 내용 전체. 서버는 있던 사본을 이것으로 바꾼다.
public struct RemoteSnapshot: Hashable, Sendable {
    public var timeZone: String
    public var items: [RemoteItem]
    public var categories: [RemoteCategory]

    public init(timeZone: String, items: [RemoteItem], categories: [RemoteCategory]) {
        self.timeZone = timeZone
        self.items = items
        self.categories = categories
    }

    public static let pastDays = 90
    public static let futureDays = 365

    /// 올릴 일정인지. "나중에"(`days == nil`)와 끝내지 않은 지난 할일은 모두, 나머지는 90일 전부터 1년 뒤까지 올린다.
    public static func includes(days: ClosedRange<LocalDate>?, isUndoneTask: Bool, today: LocalDate) -> Bool {
        guard let days else { return true }
        if isUndoneTask, days.lowerBound <= today { return true }
        return days.upperBound >= today.adding(days: -pastDays) && days.lowerBound <= today.adding(days: futureDays)
    }

    /// 사본과 반영 결과를 담은 요청 본문
    public func body(results: [RemoteResult]) throws -> Data {
        try JSONEncoder().encode(Upload(time_zone: timeZone, items: items, categories: categories, results: results))
    }

    private struct Upload: Encodable {
        let time_zone: String
        let items: [RemoteItem]
        let categories: [RemoteCategory]
        let results: [RemoteResult]
    }
}

// MARK: - 변경

/// Claude가 요청한 변경 하나. 앱이 반영하고 결과(`RemoteResult`)를 돌려준다.
public struct RemoteCommand: Hashable, Sendable {
    public enum Change: Hashable, Sendable {
        /// 새 일정. `id`, 완료·취소선, 순서, 모양은 앱이 정한다.
        case create(Draft)
        case update(Patch)
        /// `nil`이면 "나중에"로
        case reschedule(RemoteSchedule?)
        case setStatus(Status)
        /// 이 버전의 앱이 모르는 변경이거나 값이 잘못됐다. 반영하지 않고 `invalid`로 알린다.
        case unsupported
    }

    public struct Draft: Hashable, Sendable {
        public var title: String
        public var body: String?
        public var isTask: Bool
        public var categoryID: UUID?
        public var schedule: RemoteSchedule?
        public var reminders: [ReminderOption]

        public init(
            title: String,
            body: String? = nil,
            isTask: Bool = false,
            categoryID: UUID? = nil,
            schedule: RemoteSchedule? = nil,
            reminders: [ReminderOption] = []
        ) {
            self.title = title
            self.body = body
            self.isTask = isTask
            self.categoryID = categoryID
            self.schedule = schedule
            self.reminders = reminders
        }
    }

    /// 고칠 칸만 `.set`이다. `.set(nil)`은 지우기다.
    public struct Patch: Hashable, Sendable {
        public enum Edit<Value: Hashable & Sendable>: Hashable, Sendable {
            case keep
            case set(Value?)
        }

        public var title: String?
        public var body: Edit<String> = .keep
        public var isTask: Bool?
        public var categoryID: Edit<UUID> = .keep
        public var reminders: [ReminderOption]?

        public init() {}
    }

    public enum Status: String, Codable, Sendable {
        case open, completed, cancelled
    }

    public let seq: Int
    public let itemID: UUID
    /// 요청할 때의 제목. 반영하지 못했을 때 사용자에게 보여 준다.
    public let title: String
    public let createdAt: Date
    public let change: Change

    public init(seq: Int, itemID: UUID, title: String, createdAt: Date, change: Change) {
        self.seq = seq
        self.itemID = itemID
        self.title = title
        self.createdAt = createdAt
        self.change = change
    }

    /// 서버 응답(`{"commands": [...]}`)
    public static func decodeList(_ data: Data) throws -> [RemoteCommand] {
        try JSONDecoder().decode(Response.self, from: data).commands
    }

    private struct Response: Decodable {
        let commands: [RemoteCommand]
    }
}

extension RemoteCommand: Decodable {
    private enum CodingKeys: String, CodingKey {
        case seq, title, kind, payload
        case itemID = "item_id"
        case createdAt = "created_at"
    }

    private enum PayloadKeys: String, CodingKey {
        case schedule, status
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        seq = try container.decode(Int.self, forKey: .seq)
        itemID = try container.decode(UUID.self, forKey: .itemID)
        title = try container.decode(String.self, forKey: .title)
        guard let date = try container.decodeTimestampIfPresent(forKey: .createdAt) else {
            throw DecodingError.valueNotFound(Date.self, .init(codingPath: [CodingKeys.createdAt], debugDescription: "No created_at"))
        }
        createdAt = date
        // 내용 하나를 읽지 못해도 나머지 변경은 반영한다.
        change = (try? Self.decodeChange(in: container)) ?? .unsupported
    }

    private static func decodeChange(in container: KeyedDecodingContainer<CodingKeys>) throws -> Change {
        switch try container.decode(String.self, forKey: .kind) {
        case "create":
            return .create(try container.decode(Draft.self, forKey: .payload))
        case "update":
            return .update(try container.decode(Patch.self, forKey: .payload))
        case "reschedule":
            let payload = try container.nestedContainer(keyedBy: PayloadKeys.self, forKey: .payload)
            // 칸이 아예 없으면 "나중에"로 보내라는 뜻으로 잘못 읽지 않는다.
            guard payload.contains(.schedule) else { return .unsupported }
            return .reschedule(try payload.decodeIfPresent(RemoteSchedule.self, forKey: .schedule))
        case "set_status":
            let payload = try container.nestedContainer(keyedBy: PayloadKeys.self, forKey: .payload)
            return .setStatus(try payload.decode(Status.self, forKey: .status))
        default:
            return .unsupported
        }
    }
}

extension RemoteCommand.Draft: Decodable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: RemoteItem.CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        body = try container.decodeIfPresent(String.self, forKey: .body)
        isTask = try container.decode(Bool.self, forKey: .isTask)
        categoryID = try container.decodeIfPresent(UUID.self, forKey: .categoryID)
        schedule = try container.decodeIfPresent(RemoteSchedule.self, forKey: .schedule)
        reminders = try container.decodeReminders(forKey: .reminders)
    }
}

extension RemoteCommand.Patch: Decodable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: RemoteItem.CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        if container.contains(.body) {
            body = .set(try container.decodeIfPresent(String.self, forKey: .body))
        }
        isTask = try container.decodeIfPresent(Bool.self, forKey: .isTask)
        if container.contains(.categoryID) {
            categoryID = .set(try container.decodeIfPresent(UUID.self, forKey: .categoryID))
        }
        if container.contains(.reminders) {
            reminders = try container.decodeReminders(forKey: .reminders)
        }
    }
}

/// 변경을 반영한 결과
public struct RemoteResult: Hashable, Sendable, Codable {
    public enum Status: String, Codable, Sendable {
        case applied
        /// 앱에서 그 뒤에 고쳐서, 앱의 내용을 남겼다.
        case conflict
        /// 앱에서 지운 일정이다.
        case notFound = "not_found"
        case invalid
    }

    public let seq: Int
    public let status: Status

    public init(seq: Int, status: Status) {
        self.seq = seq
        self.status = status
    }
}

/// 반영하지 못한 변경. 설정 화면에 보여 준다.
public struct RemoteProblem: Hashable, Sendable, Codable, Identifiable {
    public let seq: Int
    public let title: String
    public let status: RemoteResult.Status

    public var id: Int { seq }

    public init(seq: Int, title: String, status: RemoteResult.Status) {
        self.seq = seq
        self.title = title
        self.status = status
    }

    public var koreanReason: String {
        switch status {
        case .conflict: "앱에서 나중에 고쳐서 앱의 내용을 남겼습니다."
        case .notFound: "앱에서 지운 일정입니다."
        case .applied, .invalid: "이 앱에서 쓸 수 없는 내용입니다."
        }
    }
}

// MARK: - 서버

/// 서버 주소와 키
public enum RemoteServer {
    /// 서버가 받는 가장 짧은 키(`auth.ts`)
    public static let minimumKeyLength = 32

    /// 적은 주소를 `/sync`, `/mcp`를 뺀 서버 주소로 다듬는다. HTTPS가 아니거나 주소가 아니면 `nil`.
    public static func baseURL(from text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: text),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil
        else { return nil }
        var base = URLComponents()
        base.scheme = "https"
        base.host = host
        base.port = components.port
        var path = components.path.split(separator: "/").map(String.init)
        if let last = path.last, ["mcp", "sync"].contains(last) {
            path.removeLast()
        }
        base.path = path.isEmpty ? "" : "/" + path.joined(separator: "/")
        return base.url
    }

    /// 무작위 키(64자)
    public static func makeKey() -> String {
        // SystemRandomNumberGenerator는 암호용으로 안전한 난수를 쓴다.
        (0..<64).map { _ in String(Int.random(in: 0..<16), radix: 16) }.joined()
    }
}

/// 서버와 주고받지 못한 이유
public enum RemoteSyncFailure: Error, Hashable, Sendable {
    case invalidURL
    case keyTooShort
    case keyRejected
    /// 서버에 키(`DAYGRID_APP_KEY`)가 없거나 짧다.
    case keyMissingOnServer
    case wrongAddress
    /// Supabase 무료 프로젝트가 쓰지 않아 멈췄다.
    case paused
    case tooLarge
    case network
    /// 서버가 올린 내용을 거절했다(어느 칸이 잘못됐는지만 담긴다).
    case rejected(message: String)
    case server(status: Int)
    /// 서버가 아닌 곳(로그인 화면 등)이 답했거나 모르는 모양이다.
    case unexpectedResponse
    /// 기기에 저장하지 못했다.
    case storage
    case keychain
    case testRun

    /// 응답이 성공이면 `nil`.
    public init?(status: Int, body: Data) {
        switch status {
        case 200: return nil
        case 400: self = .rejected(message: Self.message(in: body) ?? "400")
        case 401: self = .keyRejected
        case 404: self = .wrongAddress
        case 413: self = .tooLarge
        case 503: self = Self.message(in: body)?.contains("key is not configured") == true ? .keyMissingOnServer : .server(status: status)
        case 540: self = .paused
        default: self = .server(status: status)
        }
    }

    private static func message(in body: Data) -> String? {
        try? JSONDecoder().decode([String: String].self, from: body)["error"]
    }

    public var koreanText: String {
        switch self {
        case .invalidURL: "서버 주소가 올바르지 않습니다. https://로 시작하는 주소를 넣어 주세요."
        case .keyTooShort: "앱 키는 \(RemoteServer.minimumKeyLength)자 이상이어야 합니다."
        case .keyRejected: "앱 키가 서버의 DAYGRID_APP_KEY와 다릅니다."
        case .keyMissingOnServer: "서버에 DAYGRID_APP_KEY가 없거나 \(RemoteServer.minimumKeyLength)자보다 짧습니다."
        case .wrongAddress: "그 주소에 DayGrid 서버가 없습니다. 주소를 확인해 주세요."
        case .paused: "서버가 멈춰 있습니다. Supabase에서 프로젝트를 다시 켜 주세요."
        case .tooLarge: "올릴 내용이 너무 큽니다."
        case .network: "네트워크에 연결되지 않았습니다. 다음에 앱을 열 때 다시 시도합니다."
        case .rejected(let message): "서버가 내용을 받지 않았습니다. (\(message))"
        case .server(let status): "서버 오류입니다. 나중에 다시 시도합니다. (\(status))"
        case .unexpectedResponse: "서버의 응답을 읽지 못했습니다. 주소를 확인해 주세요."
        case .storage: "일정을 읽거나 저장하지 못했습니다."
        case .keychain: "앱 키를 이 기기에 저장하지 못했습니다."
        case .testRun: "이 실행에서는 서버에 연결하지 않습니다."
        }
    }
}

// MARK: - 도우미

/// 시각(예: "2026-10-20T01:00:00.000Z")
enum RemoteTimestamp {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func text(_ date: Date) -> String {
        date.formatted(fractional)
    }

    static func date(_ text: String) -> Date? {
        (try? fractional.parse(text)) ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

extension KeyedDecodingContainer {
    fileprivate func decodeTimestampIfPresent(forKey key: Key) throws -> Date? {
        guard let text = try decodeIfPresent(String.self, forKey: key) else { return nil }
        guard let date = RemoteTimestamp.date(text) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Expected an ISO 8601 time")
        }
        return date
    }

    fileprivate func decodeReminders(forKey key: Key) throws -> [ReminderOption] {
        try decode([String].self, forKey: key).map { name in
            guard let option = ReminderOption(remoteName: name) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "Unknown reminder")
            }
            return option
        }
    }
}
