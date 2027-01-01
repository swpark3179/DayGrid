import DayGridCore
import Foundation
import SwiftData

/// Claude가 요청한 변경을 앱의 일정에 반영하고, 일정을 서버에 올릴 모양으로 바꾼다.
///
/// 결과는 서버가 사본에 반영한 것(`supabase/functions/daygrid/model.ts`의 `apply`)과 같아야 한다.
/// `RemoteCommandTests`와 서버 테스트가 같은 사례 파일로 확인한다.
@MainActor
struct RemoteCommandApplier {
    let context: ModelContext
    /// Claude가 본 시간대(마지막으로 올린 사본의 시간대)
    let timeZone: TimeZone

    /// 받은 순서대로 반영한다. 저장은 부르는 쪽이 한다.
    func apply(_ commands: [RemoteCommand]) throws -> [RemoteResult] {
        // 같은 묶음에서 막 만든 일정도 찾도록 한 번 찾은 것은 들고 있는다.
        var items: [UUID: Item] = [:]
        return try commands.sorted { $0.seq < $1.seq }.map { command in
            let id = command.itemID
            if items[id] == nil {
                items[id] = try context.fetch(FetchDescriptor<Item>(predicate: #Predicate { $0.id == id })).first
            }
            let (item, status) = try apply(command, to: items[id])
            items[id] = item
            return RemoteResult(seq: command.seq, status: status)
        }
    }

    private func apply(_ command: RemoteCommand, to item: Item?) throws -> (Item?, RemoteResult.Status) {
        if case .create(let draft) = command.change {
            // 이미 있으면 앞서 반영한 것이다(결과를 알리지 못하고 끊긴 경우).
            if let item { return (item, .applied) }
            guard let title = Self.title(draft.title) else { return (nil, .invalid) }
            return (try create(draft, title: title, command: command), .applied)
        }
        guard let item else { return (nil, .notFound) }
        // 요청한 뒤에 앱에서 고쳤으면 앱의 내용을 남긴다.
        guard item.updatedAt <= command.createdAt else { return (item, .conflict) }

        switch command.change {
        case .create, .unsupported:
            return (item, .invalid)
        case .update(let patch):
            guard try update(item, with: patch) else { return (item, .invalid) }
        case .reschedule(let schedule?):
            place(schedule, on: item)
        case .reschedule(nil):
            if item.isScheduled {
                item.moveToInbox(order: Item.topInboxOrder(in: context), timeZone: timeZone)
            }
        case .setStatus(.completed):
            guard item.isTask else { return (item, .invalid) }
            if !item.isCompleted {
                item.toggleCompletion(now: command.createdAt)
            }
        case .setStatus(.cancelled):
            item.setCancelled(true, now: command.createdAt)
        case .setStatus(.open):
            if item.isCompleted {
                item.toggleCompletion(now: command.createdAt)
            }
            item.setCancelled(false, now: command.createdAt)
        }
        // 지금이 아니라 요청한 시각으로 둔다. 동기화하는 사이 이어서 온 다음 변경을 앱의 수정으로 잘못 보지 않고,
        // 결과를 알리지 못해 같은 변경이 다시 와도 충돌이 되지 않는다.
        item.updatedAt = command.createdAt
        return (item, .applied)
    }

    private func create(_ draft: RemoteCommand.Draft, title: String, command: RemoteCommand) throws -> Item {
        let item = Item(title: title, isTask: draft.isTask)
        item.id = command.itemID
        item.body = Self.body(draft.body)
        item.reminderMask = ReminderOption.mask(of: draft.reminders)
        item.createdAt = command.createdAt
        if draft.schedule == nil {
            item.inboxOrder = Item.topInboxOrder(in: context)
        }
        context.insert(item)
        item.category = try category(draft.categoryID)
        if let schedule = draft.schedule {
            place(schedule, on: item)
        }
        item.updatedAt = command.createdAt
        return item
    }

    /// 쓸 수 없는 값이면 아무것도 바꾸지 않고 `false`.
    private func update(_ item: Item, with patch: RemoteCommand.Patch) throws -> Bool {
        if let text = patch.title {
            guard let title = Self.title(text) else { return false }
            item.title = title
        }
        if case .set(let text) = patch.body {
            item.body = Self.body(text)
        }
        if case .set(let id) = patch.categoryID {
            item.category = try category(id)
        }
        if let reminders = patch.reminders {
            item.reminderMask = ReminderOption.mask(of: reminders)
        }
        if let isTask = patch.isTask {
            item.isTask = isTask
            if !isTask {
                item.completedAt = nil
            }
        }
        return true
    }

    private func place(_ schedule: RemoteSchedule, on item: Item) {
        if let dates = schedule.dates(in: timeZone) {
            item.scheduleTimed(start: dates.start, end: dates.end, timeZone: timeZone)
        } else {
            item.scheduleAllDay(from: schedule.startDay, through: schedule.endDay)
        }
    }

    /// 그 사이에 지운 카테고리면 카테고리 없음으로 둔다.
    private func category(_ id: UUID?) throws -> ItemCategory? {
        guard let id else { return nil }
        return try context.fetch(FetchDescriptor<ItemCategory>(predicate: #Predicate { $0.id == id })).first
    }

    private static func title(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func body(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}

extension RemoteSnapshot {
    /// 서버에 올릴 내용. 읽지 못하면 오류를 던진다. 빈 사본을 올려 서버의 내용을 지우지 않게 한다.
    @MainActor
    static func make(in context: ModelContext, now: Date = Date(), timeZone: TimeZone = .current) throws -> RemoteSnapshot {
        let today = LocalDate(now, in: timeZone)
        let items = try context.fetch(FetchDescriptor<Item>(sortBy: [SortDescriptor(\.createdAt), SortDescriptor(\.title)]))
        let categories = try context.fetch(FetchDescriptor<ItemCategory>(sortBy: [SortDescriptor(\.sortOrder), SortDescriptor(\.createdAt)]))
        return RemoteSnapshot(
            timeZone: timeZone.identifier,
            items: items
                .filter { item in
                    let days = item.calendarEntry(in: timeZone).map { $0.startDay...$0.endDay }
                    let isUndoneTask = item.isTask && !item.isCompleted && !item.isCancelled
                    return includes(days: days, isUndoneTask: isUndoneTask, today: today)
                }
                .map { $0.remoteItem(in: timeZone) },
            categories: categories.map {
                RemoteCategory(id: $0.id, name: $0.name, colorHex: $0.colorHex, sortOrder: $0.sortOrder)
            }
        )
    }
}

extension Item {
    /// 서버에 올릴 모양
    func remoteItem(in timeZone: TimeZone = .current) -> RemoteItem {
        var schedule: RemoteSchedule?
        if isAllDay, let startDay {
            schedule = .allDay(from: startDay, through: endDay ?? startDay)
        } else if isScheduled, let startDate {
            schedule = .timed(start: startDate, end: endDate ?? startDate, in: timeZone)
        }
        // 모양은 "나중에" 항목에만 둔다. 미룬 적이 없는 종일 항목은 기본값과 같으므로 적지 않는다.
        let hasHint = schedule == nil && (hintDayCount > 0 || !isAllDay)
        return RemoteItem(
            id: id,
            title: title,
            body: body,
            isTask: isTask,
            categoryID: category?.id,
            schedule: schedule,
            hint: hasHint ? RemoteHint(scheduleHint) : nil,
            completedAt: completedAt,
            cancelledAt: cancelledAt,
            reminders: ReminderOption.options(in: reminderMask),
            inboxOrder: inboxOrder
        )
    }
}
