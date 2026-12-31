import DayGridCore
import SwiftData
import SwiftUI

/// 오늘까지 남은 할일 목록. 그날 처음 앱을 열 때 저절로 뜨고(`RootView`), 달력 배너를 눌러도 열린다.
///
/// - 지난 할일(오래된 것부터)과 오늘 할일로 나눈다. 기준은 앱 아이콘 배지와 같다(Core `PendingTasks`).
/// - 행마다 완료 체크와 "오늘로"(지난 할일만), "내일로" 버튼을 바로 보인다. 밀기 뒤에 숨기지 않는다. 글자를 누르면 편집이다.
/// - 완료하거나 미루면 행이 빠지므로 "실행 취소" 토스트를 띄운다.
struct PendingTasksSheet: View {
    let today: LocalDate

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(filter: Item.undoneDatedTaskPredicate) private var items: [Item]
    @State private var editingItem: Item?
    @State private var toast = UndoToastState()
    @State private var completedCount = 0

    var body: some View {
        let pending = Item.pendingTasks(in: items, on: today)
        let itemsByID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        NavigationStack {
            List {
                if pending.isEmpty {
                    ContentUnavailableView(
                        "남은 할일 없음",
                        systemImage: "checkmark.circle",
                        description: Text("오늘까지의 할일을 모두 정리했습니다.")
                    )
                    .listRowBackground(Color.clear)
                }
                section("지난 할일", rows: pending.overdue, itemsByID: itemsByID)
                section("오늘", rows: pending.today, itemsByID: itemsByID)
            }
            .accessibilityIdentifier("pending.list")
            .navigationTitle("남은 할일")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }
                }
            }
            .sheet(item: $editingItem) { item in
                ItemEditorView(mode: .edit(item))
            }
        }
        .undoToast(toast)
        .sensoryFeedback(.success, trigger: completedCount)
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func section(_ title: String, rows: [PendingTasks.Row], itemsByID: [UUID: Item]) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { row in
                    if let item = itemsByID[row.id] {
                        PendingTaskRow(
                            item: item,
                            row: row,
                            onComplete: { complete(item) },
                            onEdit: {
                                toast.dismiss()
                                editingItem = item
                            },
                            onPostpone: { postpone(item, to: $0 ? today.adding(days: 1) : today, name: $0 ? "내일로" : "오늘로") }
                        )
                    }
                }
            }
        }
    }

    private func complete(_ item: Item) {
        change(item, message: "‘\(item.title)’ 완료함", systemImage: "checkmark.circle.fill") {
            item.toggleCompletion()
        }
        completedCount += 1
    }

    private func postpone(_ item: Item, to day: LocalDate, name: String) {
        change(item, message: "‘\(item.title)’ \(name) 옮김", systemImage: "calendar") {
            item.postpone(to: day)
        }
    }

    /// 바꾸고 바로 저장한 뒤 되돌리기 토스트를 띄운다. 저장하면 앱 아이콘 배지와 알림도 다시 맞춘다(`RootView`).
    private func change(_ item: Item, message: String, systemImage: String, action: () -> Void) {
        let snapshot = ItemSnapshot(item)
        withAnimation(.snappy) {
            action()
        }
        try? modelContext.save()
        toast.show(message, systemImage: systemImage) { [modelContext] in
            withAnimation(.snappy) {
                snapshot.apply(to: item)
            }
            try? modelContext.save()
        }
    }
}

private struct PendingTaskRow: View {
    let item: Item
    let row: PendingTasks.Row
    let onComplete: () -> Void
    let onEdit: () -> Void
    /// 참이면 내일로, 거짓이면 오늘로 옮긴다.
    let onPostpone: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(action: onComplete) {
                CompletionCheckmark(isDone: false, isPending: true)
                    .frame(minWidth: 32, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("\(item.title) 완료로 표시")

            VStack(alignment: .leading, spacing: 8) {
                Button(action: onEdit) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .foregroundStyle(Color.primary)
                        Text(row.state.koreanText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DayStyle.pendingTaskColor)
                        Text(dateText)
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("편집 화면을 엽니다")

                HStack(spacing: 8) {
                    if case .overdue = row.state {
                        Button("오늘로") { onPostpone(false) }
                            .accessibilityLabel("\(item.title) 오늘로 옮기기")
                    }
                    Button("내일로") { onPostpone(true) }
                        .accessibilityLabel("\(item.title) 내일로 미루기")
                }
                .buttonStyle(.bordered)
                .font(.footnote.weight(.semibold))
            }
        }
        .padding(.vertical, 4)
    }

    /// 하루짜리면 날짜를 앞에 붙인다. 기간 할일의 문구에는 날짜가 이미 들어 있다.
    private var dateText: String {
        let time = ItemTimeText.describe(item, row: row.agendaRow)
        return row.agendaRow.totalDays > 1 ? time : "\(row.startDay.koreanMonthDayWeekdayText) · \(time)"
    }
}
