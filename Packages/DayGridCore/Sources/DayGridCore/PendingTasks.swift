import Foundation

/// 남은 할일: 날짜가 오늘이거나 이전인데 아직 끝내지 않은 할일(사용자 요청 2026-12-31).
/// 달력 배너, 남은 할일 목록, 달력 칸과 하루 상세의 강조가 모두 이 기준을 쓴다.
///
/// - 수는 앱 아이콘 배지(`TaskBadge`)와 같다. 시작일이 오늘 이하인 할일을 한 번씩 센다.
/// - 입력에 끝낸 할일은 넣지 않는다. 할일이 아닌 일정과 취소선을 그은 할일은 여기서 거른다.
/// - 끝나는 날이 오늘보다 앞서면 지난 할일, 아니면(진행 중인 기간 할일 포함) 오늘 할일이다.
public struct PendingTasks: Sendable, Equatable {
    public enum State: Hashable, Sendable {
        /// 끝나는 날에서 며칠 지났는지(1부터)
        case overdue(days: Int)
        case today

        /// 행에 붙이는 문구. 예: "2일 지남", "오늘까지 남음"
        public var koreanText: String {
            switch self {
            case .overdue(let days): "\(days)일 지남"
            case .today: "오늘까지 남음"
            }
        }
    }

    public struct Row: Sendable, Equatable, Identifiable {
        public let id: UUID
        public let state: State
        public let startDay: LocalDate
        /// 시간 문구를 만들 때 쓰는 값. 기간 할일이면 오늘(지난 할일은 마지막 날)이 몇째 날인지 담는다.
        public let agendaRow: DayAgenda.Row
    }

    /// 지난 할일. 오래된 것부터
    public let overdue: [Row]
    /// 오늘 할일. 먼저 시작한 것 → 종일 → 시작 시각 순
    public let today: [Row]

    public var count: Int { overdue.count + today.count }
    public var isEmpty: Bool { count == 0 }

    /// 달력 배너의 문구. 예: "남은 할일 3 · 지난 할일 2", 지난 것이 없으면 "남은 할일 1"
    public var bannerText: String {
        overdue.isEmpty ? "남은 할일 \(count)" : "남은 할일 \(count) · 지난 할일 \(overdue.count)"
    }

    /// 끝내지 않은 `entry`가 `today`에 남은 할일인지. 아니면 `nil`
    public static func state(of entry: CalendarEntry, today: LocalDate) -> State? {
        guard entry.isTask, !entry.isCancelled, entry.startDay <= today else { return nil }
        return entry.endDay < today ? .overdue(days: entry.endDay.days(until: today)) : .today
    }

    /// `entries`(끝내지 않은 것)에서 남은 할일을 골라 두 묶음으로 나눈다.
    public static func make(entries: [CalendarEntry], today: LocalDate) -> PendingTasks {
        var overdue: [(entry: CalendarEntry, row: Row)] = []
        var current: [(entry: CalendarEntry, row: Row)] = []
        for entry in entries {
            guard let state = Self.state(of: entry, today: today) else { continue }
            let row = Row(
                id: entry.id,
                state: state,
                startDay: entry.startDay,
                agendaRow: DayAgenda.Row(
                    id: entry.id,
                    dayNumber: entry.startDay.days(until: min(today, entry.endDay)) + 1,
                    totalDays: entry.startDay.days(until: entry.endDay) + 1
                )
            )
            if state == .today {
                current.append((entry, row))
            } else {
                overdue.append((entry, row))
            }
        }

        func startsEarlier(_ a: CalendarEntry, _ b: CalendarEntry) -> Bool {
            if a.startDay != b.startDay { return a.startDay < b.startDay }
            // 종일은 시각이 없으므로 맨 앞이다.
            let aMinute = a.startMinute ?? -1
            let bMinute = b.startMinute ?? -1
            if aMinute != bMinute { return aMinute < bMinute }
            return a.id.uuidString < b.id.uuidString
        }
        overdue.sort { a, b in
            a.entry.endDay != b.entry.endDay ? a.entry.endDay < b.entry.endDay : startsEarlier(a.entry, b.entry)
        }
        current.sort { startsEarlier($0.entry, $1.entry) }
        return PendingTasks(overdue: overdue.map(\.row), today: current.map(\.row))
    }
}
