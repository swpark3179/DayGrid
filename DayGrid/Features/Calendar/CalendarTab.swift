import DayGridCore
import SwiftData
import SwiftUI
import TipKit

/// 첫 화면. 좌우로 넘기는 월간 달력.
struct CalendarTab: View {
    let today: LocalDate
    /// 오늘까지 남은 할일. 있으면 머리 줄 아래에 배너를 고정한다.
    var pendingTasks: PendingTasks
    /// 배너를 누르면 부른다. RootView가 남은 할일 목록을 연다.
    var onShowPendingTasks: () -> Void
    /// 값이 들어오면 그 달로 넘기고 하루 상세를 연다(알림을 눌렀을 때).
    @Binding var dayToOpen: LocalDate?
    /// 값이 들어오면 그 달로 넘긴다("나중에" 항목을 달력에 넣었을 때).
    @Binding var monthToShow: LocalDate?
    /// 일정 편집에서 "나중에 할일로 미루기"를 누르면, 하루 상세가 닫힌 뒤 부른다. RootView가 "나중에" 탭을 연다.
    var onShowInbox: () -> Void = {}

    @AppStorage(AppSettings.firstWeekdayKey) private var firstWeekday = 1
    @Query private var people: [Person]
    @State private var selectedMonth: Int
    @State private var selectedDay: DaySelection?
    @State private var editorMode: ItemEditorView.Mode?
    @State private var isShowingBirthdays = false
    @State private var isPickingMonth = false
    /// 하루 상세가 닫히면 "나중에" 탭을 열지(일정 편집에서 미뤘을 때)
    @State private var opensInboxAfterDismiss = false
    /// 기간 만들기 팁을 보일지(`RangePressTip.shouldDisplayUpdates`). 숨긴 팁이 자리를 차지하지 않게 따로 둔다.
    @State private var showsRangeTip = false

    /// 오늘 기준 앞뒤로 넘길 수 있는 달 수.
    private static let monthsAroundToday = 120

    /// 넘길 수 있는 달(`monthIndex`). "나중에"의 달력 덮개도 같은 범위를 쓴다.
    static func monthRange(around today: LocalDate) -> ClosedRange<Int> {
        (today.monthIndex - monthsAroundToday)...(today.monthIndex + monthsAroundToday)
    }

    init(
        today: LocalDate,
        pendingTasks: PendingTasks,
        onShowPendingTasks: @escaping () -> Void,
        dayToOpen: Binding<LocalDate?> = .constant(nil),
        monthToShow: Binding<LocalDate?> = .constant(nil),
        onShowInbox: @escaping () -> Void = {}
    ) {
        self.today = today
        self.pendingTasks = pendingTasks
        self.onShowPendingTasks = onShowPendingTasks
        _dayToOpen = dayToOpen
        _monthToShow = monthToShow
        self.onShowInbox = onShowInbox
        _selectedMonth = State(initialValue: today.monthIndex)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                if !pendingTasks.isEmpty {
                    PendingTaskBanner(pendingTasks: pendingTasks, onShow: onShowPendingTasks)
                }
                upcomingBirthdayBanner
                // 꾹 눌러 기간 만들기는 보이지 않는 동작이라 처음 한 번 알려 준다. 격자 밖에 둔다.
                if showsRangeTip {
                    TipView(RangePressTip())
                        .padding(.horizontal)
                        .padding(.bottom, 6)
                }
                WeekdayHeader(firstWeekday: firstWeekday)
                TabView(selection: $selectedMonth) {
                    ForEach(monthRange, id: \.self) { index in
                        MonthPageView(
                            month: LocalDate(firstDayOfMonthIndex: index),
                            today: today,
                            firstWeekday: firstWeekday,
                            onSelectDay: { selectedDay = DaySelection(date: $0) },
                            onAddItem: { editorMode = .new($0) },
                            onAddRange: { editorMode = .newRange($0, $1) },
                            onPage: { page(by: $0) }
                        )
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }
            .toolbar(.hidden, for: .navigationBar)
            .task {
                for await shouldDisplay in RangePressTip().shouldDisplayUpdates {
                    withAnimation(.snappy) { showsRangeTip = shouldDisplay }
                }
            }
            .sheet(item: $selectedDay, onDismiss: { showInboxIfDeferred() }) { selection in
                // 시트 높이(보통 medium/large, 옮기는 동안 작게)는 DayDetailView가 정한다.
                DayDetailView(date: selection.date) {
                    // 하루 상세를 닫으면 위의 편집 시트도 함께 닫힌다. 탭은 시트가 다 닫힌 뒤 바꾼다.
                    opensInboxAfterDismiss = true
                    selectedDay = nil
                }
            }
            .sheet(item: $editorMode) { mode in
                ItemEditorView(mode: mode)
            }
            .onChange(of: dayToOpen, initial: true) { _, day in
                guard let day else { return }
                dayToOpen = nil
                selectedMonth = day.monthIndex
                selectedDay = DaySelection(date: day)
            }
            .onChange(of: monthToShow, initial: true) { _, day in
                guard let day else { return }
                monthToShow = nil
                // 먼 달로 건너뛸 때 사이의 달을 모두 넘기는 애니메이션은 하지 않는다.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    selectedMonth = day.monthIndex
                }
            }
            .sheet(isPresented: $isPickingMonth) {
                MonthPickerSheet(selectedMonth: selectedMonth, todayMonth: today.monthIndex, range: monthRange) { index in
                    // 먼 달로 건너뛸 때 사이의 달을 모두 넘기는 애니메이션은 하지 않는다.
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        selectedMonth = index
                    }
                    if index == today.monthIndex {
                        pulseToday()
                    }
                }
                .presentationDetents([.medium])
            }
            .sheet(isPresented: $isShowingBirthdays) {
                NavigationStack {
                    BirthdayListView(today: today)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("닫기") { isShowingBirthdays = false }
                            }
                        }
                }
            }
        }
    }

    /// 30일 안에 생일인 사람이 있으면 헤더 아래에 한 줄로 알린다. 누르면 생일 목록이 열린다.
    @ViewBuilder
    private var upcomingBirthdayBanner: some View {
        let names = Dictionary(people.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let upcoming = UpcomingBirthday.list(people.map { (id: $0.id, birthday: $0.birthday) }, today: today)
            .sorted { ($0.daysLeft, names[$0.id] ?? "") < ($1.daysLeft, names[$1.id] ?? "") }
        if let first = upcoming.first, let name = names[first.id] {
            Button {
                isShowingBirthdays = true
            } label: {
                HStack(spacing: 6) {
                    Text("🎂")
                    Text(upcoming.count > 1
                        ? "\(name) \(first.koreanDDay) 외 \(upcoming.count - 1)명"
                        : "\(name) \(first.koreanDDay)")
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .font(.footnote)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal)
            .padding(.bottom, 6)
            .accessibilityIdentifier("calendar.birthdays")
        }
    }

    private func showInboxIfDeferred() {
        guard opensInboxAfterDismiss else { return }
        opensInboxAfterDismiss = false
        onShowInbox()
    }

    /// 이전·다음 달로 넘긴다(꾹 눌러 끄는 중 가장자리에 머무를 때).
    private func page(by delta: Int) {
        let next = selectedMonth + delta
        guard monthRange.contains(next) else { return }
        withAnimation {
            selectedMonth = next
        }
    }

    /// 오늘로 돌아간다. 바로 옆 달이면 넘기는 애니메이션을 하고, 더 멀면 사이의 달을 모두 넘기지 않도록 바로 바꾼다.
    /// 어느 쪽이든 오늘 칸이 한 번 빛나서 어디인지 보이게 한다.
    private func goToToday() {
        if abs(selectedMonth - today.monthIndex) <= 1 {
            withAnimation {
                selectedMonth = today.monthIndex
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                selectedMonth = today.monthIndex
            }
        }
        pulseToday()
    }

    private func pulseToday() {
        CalendarDropState.shared.land(itemID: nil, days: today...today)
    }

    /// 헤더의 + 버튼으로 추가할 날짜. 이번 달을 보고 있으면 오늘, 아니면 보고 있는 달의 1일.
    private var dayForNewItem: LocalDate {
        selectedMonth == today.monthIndex ? today : LocalDate(firstDayOfMonthIndex: selectedMonth)
    }

    private var monthRange: ClosedRange<Int> {
        Self.monthRange(around: today)
    }

    /// 왼쪽 위 연·월. 누르면 연·월을 골라 바로 이동한다.
    /// 제목 글자는 UI 테스트가 찾는 그대로 두고, 옆의 화살표 버튼이 접근성 동작을 맡는다.
    private var header: some View {
        HStack {
            HStack(spacing: 4) {
                // 달을 넘기면 숫자가 넘긴 방향으로 굴러간다.
                Text(LocalDate(firstDayOfMonthIndex: selectedMonth).koreanMonthTitle)
                    .font(.title2.bold())
                    .contentTransition(.numericText(value: Double(selectedMonth)))
                    .animation(.snappy, value: selectedMonth)
                    .accessibilityAddTraits(.isHeader)
                Button("연·월 선택", systemImage: "chevron.down") {
                    isPickingMonth = true
                }
                .labelStyle(.iconOnly)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("calendar.monthTitle")
            }
            .contentShape(Rectangle())
            .onTapGesture {
                isPickingMonth = true
            }
            Spacer()
            Button("새 일정", systemImage: "plus") {
                editorMode = .new(dayForNewItem)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("calendar.add")
            Button("오늘", action: goToToday)
                .buttonStyle(.bordered)
                .disabled(selectedMonth == today.monthIndex)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

/// 일 월 화 … 요일 이름 줄.
struct WeekdayHeader: View {
    let firstWeekday: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { offset in
                let weekday = (startWeekday - 1 + offset) % 7 + 1
                Text(LocalDate.koreanWeekdaySymbols[weekday - 1])
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DayStyle.color(forWeekday: weekday))
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 4)
    }

    private var startWeekday: Int {
        (1...7).contains(firstWeekday) ? firstWeekday : 1
    }
}

enum DayStyle {
    /// 공휴일 숫자와 이름. 일요일과 같은 빨강이다.
    static let publicHolidayColor = Color.red
    /// 개인 휴일 숫자와 이름(사용자 결정: 공휴일과 구별되는 주황)
    static let personalHolidayColor = Color.orange
    /// 오늘까지 남은 할일의 강조(배너, 테두리, ○, 점). 휴일은 글자 색, 남은 할일은 테두리와 점이라 구별된다.
    static let pendingTaskColor = Color.red

    /// 날짜 숫자 색: 공휴일 빨강 → 개인 휴일 주황 → 요일 색
    static func numberColor(for date: LocalDate, mark: DayMark?) -> Color {
        if mark?.isPublicHoliday == true { return publicHolidayColor }
        if mark?.isPersonalHoliday == true { return personalHolidayColor }
        return color(forWeekday: date.weekday)
    }

    /// 일요일은 빨강, 토요일은 파랑.
    static func color(forWeekday weekday: Int) -> Color {
        switch weekday {
        case 1: .red
        case 7: .blue
        default: .primary
        }
    }
}

/// 하루 상세 시트를 띄우기 위한 선택값.
struct DaySelection: Identifiable {
    let date: LocalDate

    var id: Int { date.yyyymmdd }
}
