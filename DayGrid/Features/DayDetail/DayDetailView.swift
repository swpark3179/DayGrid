import DayGridCore
import SwiftData
import SwiftUI
import TipKit
import UIKit

/// 날짜를 누르면 열리는 하루 상세 시트. 종일·기간, 시간, 할일 순으로 보여준다.
/// 반복 할일은 보여 주지 않는다. 반복 탭에서만 다룬다(사용자 결정 2026-10-22).
/// 행을 왼쪽으로 밀면 삭제·복제, 오른쪽으로 밀면 "나중에"(날짜를 비우고 나중에 목록으로)와 "취소선 긋기"가 나온다.
/// 취소선을 그은(보류·취소한) 일정은 지우지 않고 흐리게 남는다. 할일이면 남은 할일에서 빠진다(사용자 요청 2026-11-17).
///
/// 행을 꾹 누르면 옮기기가 된다(사용자 요청 2026-10-21). 시트가 내려가며 사라져 달력 전체가 보이고(사용자 요청 2026-10-23),
/// 손가락을 떼지 않고 다른 날짜 위에서 놓으면 그만큼 날짜를 옮긴다(`Item.move(byDays:)`, 시각과 길이는 그대로).
/// 화면 맨 위 가운데의 취소 표시(X), 달력 밖, 같은 날에 놓으면 그대로 두고 시트를 되돌린다.
///
/// 지우기, 복제, "나중에"는 확인 없이 바로 저장하고, 시트 아래쪽에 잠깐 "실행 취소" 토스트를 띄운다(`UndoToastState`).
/// 옮기기는 시트가 닫히므로 토스트 대신 달력의 놓은 날이 한 번 빛난다(`CalendarDropState.land`).
///
/// 설정의 보기 방식이 타임라인이면, 시간이 있는 일정과 할일은 업무 시간 타임라인(`DayTimelineView`)에 놓고
/// 종일·기간과 시간 없는 할일은 그 아래에 목록으로 보여준다. 타임라인 블록은 꾹 눌러 같은 동작을 고른다.
struct DayDetailView: View {
    let date: LocalDate
    /// 편집 화면에서 "나중에 할일로 미루기"를 누른 뒤 부른다. 부르는 쪽(달력 탭)이 이 시트를 닫고 "나중에" 탭을 연다.
    var onMovedToInbox: (() -> Void)?

    /// 옮기는 동안의 시트 높이. 시트는 감추지만(`SheetCard`) large에서 뒤로 물러난 달력이 제 크기로 돌아오도록 작게 둔다.
    static let movingDetent = PresentationDetent.height(64)

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(HolidayService.self) private var holidayService
    @Environment(AppClock.self) private var clock
    @Query private var items: [Item]
    @Query private var personalHolidays: [PersonalHoliday]
    @Query(sort: \Person.name) private var people: [Person]
    @State private var editorMode: ItemEditorView.Mode?
    @State private var readingItem: ReaderSelection?
    @AppStorage(AppSettings.dayDetailStyleKey) private var style = DayDetailStyle.list
    @AppStorage(AppSettings.workdayStartMinuteKey) private var workdayStart = AppSettings.defaultWorkdayStartMinute
    @AppStorage(AppSettings.workdayEndMinuteKey) private var workdayEnd = AppSettings.defaultWorkdayEndMinute
    @State private var detent = PresentationDetent.medium
    @State private var detentBeforeMove = PresentationDetent.medium
    @State private var movingItemID: UUID?
    @State private var moveSession = ItemMoveSession()
    @State private var contentHeight: CGFloat = 0
    /// 옮기는 동안 고정하는 목록 높이. 시트가 작아져도 목록은 그대로 두어 셀이 재사용되지 않게 한다
    /// (꾹 누른 행의 셀이 빠지면 손가락 추적이 끊긴다).
    @State private var frozenHeight: CGFloat?
    /// 옮기는 동안 투명하게 감춘 시트 카드. 취소하면 되살린다.
    @State private var hiddenSheetCard: UIView?
    @State private var toast = UndoToastState()
    /// 옮기기 팁을 보일지(`MoveItemTip.shouldDisplayUpdates`). 숨긴 팁이 빈 행으로 남지 않게 따로 둔다.
    @State private var showsMoveTip = false
    /// "할일" 묶음을 맨 위에 둘지. 남은 할일이 한 번이라도 보였으면 시트를 닫을 때까지 그대로 둔다
    /// (마지막 것을 체크하는 순간 묶음이 아래로 튀지 않게).
    @State private var putsTasksFirst = false

    init(date: LocalDate, onMovedToInbox: (() -> Void)? = nil) {
        self.date = date
        self.onMovedToInbox = onMovedToInbox
        _items = Query(filter: Item.predicate(overlapping: date...date), sort: \Item.startDayKey)
        _personalHolidays = Query(filter: PersonalHoliday.predicate(overlapping: date...date), sort: \PersonalHoliday.name)
    }

    var body: some View {
        let itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let isTimeline = style == .timeline
        let agenda = DayAgenda.make(on: date, inputs: items.compactMap(\.agendaInput), separatingTimed: isTimeline)
        let hasPendingTask = agenda.tasks.contains { itemsByID[$0.id]?.pendingState(on: clock.today) != nil }

        NavigationStack {
            List {
                if showsMoveTip, canMoveRows(agenda, isTimeline: isTimeline) {
                    TipView(MoveItemTip())
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
                }
                // 오늘까지 남은 할일이 있으면 맨 위에 둔다. 아래쪽에 있으면 중간 높이의 시트에서 보이지 않을 수 있다.
                if putsTasksFirst {
                    section("할일", rows: agenda.tasks, itemsByID: itemsByID)
                }
                specialDaysSection
                if isTimeline {
                    timelineSection(rows: agenda.timed, itemsByID: itemsByID)
                } else if agenda.isEmpty {
                    ContentUnavailableView(
                        "일정 없음",
                        systemImage: "calendar",
                        description: Text("+ 버튼으로 이 날에 일정을 추가하세요.")
                    )
                    .listRowBackground(Color.clear)
                }
                section("종일 · 기간", rows: agenda.spanning, itemsByID: itemsByID)
                if !isTimeline {
                    section("시간", rows: agenda.timed, itemsByID: itemsByID)
                }
                if !putsTasksFirst {
                    section("할일", rows: agenda.tasks, itemsByID: itemsByID)
                }
            }
            .onChange(of: hasPendingTask, initial: true) { _, hasPendingTask in
                if hasPendingTask {
                    putsTasksFirst = true
                }
            }
            .accessibilityIdentifier("dayDetail.list")
            .navigationTitle(date.koreanMonthDayWeekdayText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    // 시간을 정하지 않은 그 날 하루 일정으로 연다. 시각부터 열려면 타임라인의 빈 곳을 누른다.
                    Button("일정 추가", systemImage: "plus") {
                        editorMode = .new(date)
                    }
                    .accessibilityIdentifier("dayDetail.add")
                }
            }
            .sheet(item: $editorMode) { mode in
                ItemEditorView(mode: mode, onMovedToInbox: onMovedToInbox)
            }
            .sheet(item: $readingItem) { selection in
                ItemReaderView(item: selection.item, timeText: selection.timeText)
            }
        }
        .undoToast(toast, hidden: movingItemID != nil)
        .task {
            for await shouldDisplay in MoveItemTip().shouldDisplayUpdates {
                showsMoveTip = shouldDisplay
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        .frame(height: frozenHeight)
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents(detents, selection: $detent)
        .presentationBackgroundInteraction(movingItemID == nil ? .automatic : .enabled)
        .interactiveDismissDisabled(movingItemID != nil)
        .onDisappear {
            moveSession.end()
        }
    }

    /// 타임라인 보기. 시간이 있는 일정과 할일을 업무 시간 격자에 놓는다. 비어 있어도 격자를 그린다.
    private func timelineSection(rows: [DayAgenda.Row], itemsByID: [UUID: Item]) -> some View {
        let timeline = DayTimeline.make(
            inputs: rows.compactMap { itemsByID[$0.id]?.timelineInput(on: date) },
            workStart: workdayStart,
            workEnd: workdayEnd
        )
        return Section("타임라인") {
            DayTimelineView(
                date: date,
                today: clock.today,
                timeline: timeline,
                itemsByID: itemsByID,
                rowsByID: Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
                onEdit: { editorMode = .edit($0) },
                onShowBody: { item, timeText in
                    readingItem = ReaderSelection(item: item, timeText: timeText)
                },
                onCreate: { editorMode = .newTimed(date, minute: $0) }
            ) { item in
                Button("복제", systemImage: "plus.square.on.square") { duplicate(item) }
                Button("나중에", systemImage: "tray") { moveToInbox(item) }
                CancellationButton(item: item) { try? modelContext.save() }
                Button("삭제", systemImage: "trash", role: .destructive) { delete(item) }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
        }
    }

    /// 공휴일, 개인 휴일, 생일. 하나도 없으면 섹션을 그리지 않는다.
    @ViewBuilder
    private var specialDaysSection: some View {
        let holidays = holidayService.holidays(in: date...date)
        let birthdayPeople = people.filter { !$0.birthday.occurrences(in: date...date).isEmpty }
        if !holidays.isEmpty || !personalHolidays.isEmpty || !birthdayPeople.isEmpty {
            Section("기념일") {
                ForEach(holidays, id: \.self) { holiday in
                    SpecialDayRow(title: holiday.name, detail: "공휴일", systemImage: "flag.fill", kind: .publicHoliday)
                }
                ForEach(personalHolidays) { holiday in
                    SpecialDayRow(title: holiday.name, detail: "개인 휴일", systemImage: "sun.max.fill", kind: .personalHoliday)
                }
                ForEach(birthdayPeople) { person in
                    let detail = [person.birthday.koreanText, person.ordinalText(on: date)].compactMap { $0 }.joined(separator: " · ")
                    SpecialDayRow(title: "\(person.name) 생일", detail: detail, systemImage: "gift.fill", kind: .birthday)
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, rows: [DayAgenda.Row], itemsByID: [UUID: Item]) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { row in
                    if let item = itemsByID[row.id] {
                        AgendaRowView(item: item, row: row, pendingState: item.pendingState(on: clock.today)) { timeText in
                            readingItem = ReaderSelection(item: item, timeText: timeText)
                        }
                            .contentShape(Rectangle())
                            .gesture(WindowPressGesture { phase, point, window in
                                handlePress(phase, at: point, in: window, on: item)
                            })
                            .swipeActions {
                                Button("삭제", role: .destructive) {
                                    delete(item)
                                }
                                Button("복제") {
                                    duplicate(item)
                                }
                                .tint(.blue)
                            }
                            .swipeActions(edge: .leading) {
                                // 끝까지 밀면 첫 번째("나중에")가 바로 실행된다. 취소선은 조금만 밀어 누른다.
                                Button("나중에") {
                                    moveToInbox(item)
                                }
                                .tint(.orange)
                                CancellationButton(item: item, showsIcon: false) {
                                    try? modelContext.save()
                                }
                            }
                    }
                }
            }
        }
    }

    /// 꾹 눌러 옮길 수 있는 목록 행이 있는지(옮기기 팁을 보일지). 타임라인의 블록은 꾹 누르면 메뉴라서 세지 않는다.
    private func canMoveRows(_ agenda: DayAgenda, isTimeline: Bool) -> Bool {
        isTimeline ? !(agenda.spanning.isEmpty && agenda.tasks.isEmpty) : !agenda.isEmpty
    }

    /// 시트 높이. 옮기는 동안은 작은 높이 하나만 두어 시트가 끌려 커지지 않게 한다.
    private var detents: Set<PresentationDetent> {
        movingItemID == nil ? [.medium, .large] : [Self.movingDetent]
    }

    /// 행 누르기: 짧게 누르면 편집, 꾹 누르면 다른 날로 옮기기.
    private func handlePress(_ phase: RangePressGesture.Phase, at point: CGPoint, in window: UIWindow?, on item: Item) {
        switch phase {
        case .tap:
            editorMode = .edit(item)
        case .began:
            guard movingItemID == nil, let window else { return }
            MoveItemTip().invalidate(reason: .actionPerformed)
            toast.dismiss()
            frozenHeight = contentHeight > 0 ? contentHeight : nil
            detentBeforeMove = detent
            movingItemID = item.id
            // 시트를 닫지 않고 내리며 감춘다. 닫으면 누른 행이 창에서 빠져 손가락 추적이 끊긴다.
            hiddenSheetCard = SheetCard.containing(window.hitTest(point, with: nil))
            if let hiddenSheetCard {
                SheetCard.fade(hiddenSheetCard, visible: false)
            }
            detent = Self.movingDetent
            moveSession.begin(
                title: item.title,
                colorHex: item.category?.colorHex ?? CategoryPalette.uncategorizedHex,
                from: date,
                at: point,
                in: window,
                showsCancelMark: true
            )
        case .changed:
            moveSession.update(to: point)
        case .ended:
            guard movingItemID == item.id else { return }
            if let target = moveSession.finish(at: point) {
                item.move(byDays: date.days(until: target))
                try? modelContext.save()
                if let entry = item.calendarEntry() {
                    CalendarDropState.shared.land(itemID: item.id, days: entry.startDay...entry.endDay)
                }
                // 시트는 감춘 채로 닫는다. 달력에 옮긴 결과가 바로 보이고, 놓은 날이 한 번 빛난다.
                dismiss()
            } else {
                endMove()
            }
        case .cancelled:
            moveSession.end(animated: true)
            endMove()
        }
    }

    /// 옮기기를 그만두고 시트를 원래 높이로 되돌린다. 감춘 시트는 올라오며 다시 보인다.
    private func endMove() {
        movingItemID = nil
        detent = detentBeforeMove
        frozenHeight = nil
        if let hiddenSheetCard {
            SheetCard.fade(hiddenSheetCard, visible: true)
        }
        hiddenSheetCard = nil
    }

    private func delete(_ item: Item) {
        let snapshot = ItemSnapshot(item)
        modelContext.delete(item)
        try? modelContext.save()
        toast.show("‘\(snapshot.title)’ 삭제함", systemImage: "trash") { [modelContext] in
            modelContext.insert(snapshot.makeItem())
            try? modelContext.save()
        }
    }

    private func duplicate(_ item: Item) {
        let copy = item.duplicate()
        modelContext.insert(copy)
        try? modelContext.save()
        toast.show("‘\(item.title)’ 복제함", systemImage: "plus.square.on.square") { [modelContext] in
            modelContext.delete(copy)
            try? modelContext.save()
        }
    }

    /// 날짜를 비우고 "나중에" 목록 맨 위로 보낸다. 직전 일정의 모양은 힌트로 남는다.
    private func moveToInbox(_ item: Item) {
        let snapshot = ItemSnapshot(item)
        item.moveToInbox(order: Item.topInboxOrder(in: modelContext))
        try? modelContext.save()
        toast.show("‘\(snapshot.title)’ 나중에로 보냄", systemImage: "tray") { [modelContext] in
            snapshot.apply(to: item)
            try? modelContext.save()
        }
    }
}

private struct SpecialDayRow: View {
    enum Kind {
        case publicHoliday
        case personalHoliday
        case birthday
    }

    let title: String
    let detail: String
    let systemImage: String
    let kind: Kind

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(iconColor)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(titleColor)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var iconColor: Color {
        switch kind {
        case .publicHoliday: DayStyle.publicHolidayColor
        case .personalHoliday: DayStyle.personalHolidayColor
        case .birthday: .pink
        }
    }

    private var titleColor: Color {
        switch kind {
        case .publicHoliday: DayStyle.publicHolidayColor
        case .personalHoliday: DayStyle.personalHolidayColor
        case .birthday: .primary
        }
    }
}

/// 하루 상세의 일정 한 줄. 본문이 있으면 오른쪽 버튼으로 읽기 화면을 연다(행을 누르면 편집).
private struct AgendaRowView: View {
    let item: Item
    let row: DayAgenda.Row
    /// 오늘까지 남은 할일이면 빨간 체크박스와 문구("2일 지남")로 강조한다.
    let pendingState: PendingTasks.State?
    let onShowBody: (String) -> Void

    var body: some View {
        let timeText = ItemTimeText.describe(item, row: row)
        HStack(spacing: 12) {
            ItemMarker(item: item, isPending: pendingState != nil)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .itemTitleStyle(item)
                if let pendingState {
                    Text(pendingState.koreanText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DayStyle.pendingTaskColor)
                }
                Text(timeText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if item.bodySummary != nil {
                Button("본문 보기", systemImage: "doc.text") {
                    onShowBody(timeText)
                }
                .labelStyle(.iconOnly)
                .font(.title3)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("dayDetail.body")
            }
        }
        .padding(.vertical, 2)
    }
}

/// 옮기는 동안 하루 상세 시트를 감춘다(사용자 요청 2026-10-23: 시트를 닫아 달력이 보이게).
///
/// 시트를 정말 닫으면 꾹 누른 행이 창에서 빠져 손가락 추적이 끊긴다(Phase 11 "나중에" 끌기가 탭을 바꾸다 놓이지 않던 것과 같은 원인).
/// 그래서 시트는 띄워 둔 채 작은 높이로 내리고, 카드(배경과 그림자까지)를 투명하게 해서 닫힌 것처럼 보이게 한다.
/// 투명해도 누르던 손가락은 행의 제스처가 끝까지 받는다. 다른 손가락의 누르기는 카드를 지나 달력으로 간다.
@MainActor
private enum SheetCard {
    /// `view`가 들어 있는 시트의 카드. 띄우기 컨테이너(`UIPresentationController.containerView`) 바로 아래 뷰다.
    /// 시트 안이 아니면 `nil`
    static func containing(_ view: UIView?) -> UIView? {
        guard let view else { return nil }
        var responder: UIResponder? = view
        while let current = responder, !(current is UIViewController) {
            responder = current.next
        }
        guard var controller = responder as? UIViewController else { return nil }
        while let parent = controller.parent {
            controller = parent
        }
        // 띄운 화면이 아니면(달력 탭 등) presentationController를 읽지 않는다. 읽기만 해도 새로 만들어진다.
        guard controller.presentingViewController != nil,
              let container = controller.presentationController?.containerView
        else { return nil }
        var card = view
        while let parent = card.superview {
            if parent === container {
                return card
            }
            card = parent
        }
        return nil
    }

    /// 감출 때는 시트가 내려가는 동안 빨리 사라지고, 되살릴 때는 올라오는 동안 천천히 나타난다.
    /// 투명도만 바꾸므로 동작 줄이기에서도 그대로 쓴다.
    static func fade(_ card: UIView, visible: Bool) {
        let curve: UIView.AnimationOptions = visible ? .curveEaseOut : .curveEaseIn
        UIView.animate(withDuration: visible ? 0.3 : 0.2, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState, curve]) {
            card.alpha = visible ? 1 : 0
        }
    }
}

/// 읽기 화면을 띄우기 위한 선택값. 시간 문구는 하루 상세에서 그 날 기준으로 만든 것을 넘긴다.
private struct ReaderSelection: Identifiable {
    let item: Item
    let timeText: String

    var id: UUID { item.id }
}

extension Item {
    /// 하루 상세 목록에 넣을 값. 날짜가 없으면 `nil`.
    var agendaInput: DayAgenda.Input? {
        guard let entry = calendarEntry() else { return nil }
        return DayAgenda.Input(entry: entry, title: title, isTask: isTask, isCompleted: isCompleted, isCancelled: isCancelled)
    }

    /// 하루 상세 타임라인에 넣을 값. 종일이거나 날짜가 없거나 `date`에 걸치지 않으면 `nil`.
    func timelineInput(on date: LocalDate, timeZone: TimeZone = .current) -> DayTimeline.Input? {
        guard !isAllDay, isScheduled, let startDate else { return nil }
        return DayTimeline.Input(id: id, title: title, start: startDate, end: endDate ?? startDate, on: date, timeZone: timeZone)
    }
}
