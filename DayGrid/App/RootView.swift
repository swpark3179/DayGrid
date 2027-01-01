import Combine
import DayGridCore
import SwiftData
import SwiftUI
import UIKit

enum AppTab: Hashable {
    case calendar
    case inbox
    case recurring
    case settings
}

struct RootView: View {
    @Environment(AppClock.self) private var clock
    @Environment(HolidayService.self) private var holidays
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @State private var selectedTab: AppTab = .calendar
    @State private var inboxFocusRequest = 0
    @State private var dayToOpen: LocalDate?
    @State private var monthToShow: LocalDate?
    @State private var isShowingPendingTasks = false
    /// 남은 할일 목록이 닫힌 뒤 할 일(목록이 떠 있을 때 알림을 누르면, 닫고 나서 그 날을 연다)
    @State private var afterPendingTasks: (() -> Void)?
    /// 알림, 위젯, 퀵 액션으로 열었는지. 가려던 화면을 가리지 않도록 남은 할일 목록을 저절로 띄우지 않는다.
    @State private var openedAtDestination = false
    @Query(filter: Item.undoneDatedTaskPredicate) private var undoneTasks: [Item]
    @Query(filter: RecurringTask.activePredicate) private var activeRecurringTasks: [RecurringTask]

    /// 주기가 돌아왔는데 아직 하지 않은 반복 할일 수. 0이면 배지를 보이지 않는다.
    private var dueRecurringCount: Int {
        activeRecurringTasks.filter { $0.isDue(on: clock.today) }.count
    }

    var body: some View {
        let pendingTasks = Item.pendingTasks(in: undoneTasks, on: clock.today)
        TabView(selection: $selectedTab) {
            Tab("달력", systemImage: "calendar", value: AppTab.calendar) {
                // 일정 편집에서 "나중에 할일로 미루기"를 누르면 "나중에" 탭을 연다(사용자 요청 2026-10-22).
                CalendarTab(
                    today: clock.today,
                    pendingTasks: pendingTasks,
                    onShowPendingTasks: showPendingTasks,
                    dayToOpen: $dayToOpen,
                    monthToShow: $monthToShow
                ) {
                    selectedTab = .inbox
                }
            }
            // 다른 탭에 있어도 오늘까지 남은 할일이 보이게 한다(앱 아이콘 배지와 같은 수).
            .badge(pendingTasks.count)
            Tab("나중에", systemImage: "tray", value: AppTab.inbox) {
                // 꾹 눌러 달력에 넣으면 달력 탭에서 그 달을 보여준다(사용자 결정 2026-10-21).
                InboxTab(focusRequest: inboxFocusRequest) { day in
                    monthToShow = day
                    selectedTab = .calendar
                }
            }
            Tab("반복", systemImage: "repeat", value: AppTab.recurring) {
                RecurringTab()
            }
            .badge(dueRecurringCount)
            Tab("설정", systemImage: "gearshape", value: AppTab.settings) {
                SettingsTab()
            }
        }
        // 달력 배너를 누르거나, 그날 처음 앱을 열 때 저절로 뜬다. 어느 탭에 있어도 뜨도록 여기에 둔다.
        .sheet(isPresented: $isShowingPendingTasks, onDismiss: {
            afterPendingTasks?()
            afterPendingTasks = nil
        }) {
            PendingTasksSheet(today: clock.today)
        }
        .task(id: scenePhase) {
            if scenePhase == .active {
                await showPendingTasksOnceADay()
            }
        }
        .task {
            WidgetSnapshotWriter.shared.write()
            Task { await RemoteSyncService.shared.sync() }
            await holidays.refreshIfNeeded()
            await NotificationScheduler.shared.sync()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                clock.refresh()
                Task { await holidays.refreshIfNeeded() }
                NotificationScheduler.shared.scheduleSync(after: .zero)
                WidgetSnapshotWriter.shared.write()
                Task { await RemoteSyncService.shared.sync() }
            case .background:
                openedAtDestination = false
                NotificationScheduler.shared.scheduleBackgroundRefresh()
                RemoteSyncService.shared.syncBeforeSuspending()
            default:
                break
            }
        }
        // 일정·생일·반복 할일이 바뀌면 알림, 위젯, Claude에 올린 사본을 다시 맞춘다.
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave).receive(on: DispatchQueue.main)) { _ in
            NotificationScheduler.shared.scheduleSync()
            WidgetSnapshotWriter.shared.scheduleWrite()
            RemoteSyncService.shared.scheduleSync()
        }
        // 잠금화면 위젯을 누르면 반복 탭을 연다.
        .onOpenURL { url in
            if let route = AppRoute(url: url) {
                show(route)
            }
        }
        // 반복 할일 알림을 누르면 반복 탭을 연다.
        .onChange(of: NotificationRouter.shared.routeToOpen, initial: true) { _, route in
            guard let route else { return }
            NotificationRouter.shared.routeToOpen = nil
            show(route)
        }
        .onChange(of: NotificationRouter.shared.dayToOpen, initial: true) { _, day in
            guard let day else { return }
            NotificationRouter.shared.dayToOpen = nil
            openDestination {
                selectedTab = .calendar
                dayToOpen = day
            }
        }
        // 앱을 쓰는 중에 자정이 지나면, 그날 시작하는 할일을 앱 아이콘 배지에 더한다.
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in
            clock.refresh()
            NotificationScheduler.shared.scheduleSync(after: .zero)
        }
        .onChange(of: QuickActionCenter.shared.pending, initial: true) { _, action in
            guard let action else { return }
            QuickActionCenter.shared.pending = nil
            openDestination {
                switch action {
                case .addTask:
                    selectedTab = .inbox
                    inboxFocusRequest += 1
                }
            }
        }
    }

    private func show(_ route: AppRoute) {
        openDestination {
            switch route {
            case .recurring:
                selectedTab = .recurring
            }
        }
    }

    /// 앱 밖(알림, 위젯, 퀵 액션)에서 고른 화면을 연다. 남은 할일 목록이 떠 있으면 먼저 닫는다.
    /// 시트가 닫히기 전에는 그 아래 화면이 다른 시트를 띄우지 못한다.
    private func openDestination(_ open: @escaping () -> Void) {
        openedAtDestination = true
        if isShowingPendingTasks {
            afterPendingTasks = open
            isShowingPendingTasks = false
        } else {
            open()
        }
    }

    private func showPendingTasks() {
        UserDefaults.standard.set(clock.today.yyyymmdd, forKey: AppSettings.pendingSheetShownDayKey)
        isShowingPendingTasks = true
    }

    /// 그날 처음 앱을 열거나 돌아왔을 때 남은 할일이 있으면 목록을 띄운다(사용자 결정 2026-12-31).
    /// 띄우지 못했으면(다른 시트가 떠 있거나 알림으로 열었으면) 띄운 날로 적지 않고 다음에 열 때 다시 본다.
    private func showPendingTasksOnceADay() async {
        // 알림을 눌러 연 경우 갈 곳이 조금 늦게 들어온다. 그것을 보고 정한다.
        try? await Task.sleep(for: .milliseconds(700))
        guard !Task.isCancelled, !openedAtDestination, !isShowingPendingTasks, !Self.isPresentingSheet else { return }
        clock.refresh()
        let undone = (try? modelContext.fetch(FetchDescriptor<Item>(predicate: Item.undoneDatedTaskPredicate))) ?? []
        guard AppSettings.showsPendingSheet(
            pendingCount: Item.pendingTasks(in: undone, on: clock.today).count,
            today: clock.today,
            shownDayKey: UserDefaults.standard.integer(forKey: AppSettings.pendingSheetShownDayKey)
        ) else { return }
        showPendingTasks()
    }

    /// 창에 시트나 알림창이 떠 있는지. 일정을 고치던 중에 앱을 나갔다 오면 그 위에 띄우지 않는다.
    private static var isPresentingSheet: Bool {
        UIApplication.shared.connectedScenes.contains { scene in
            (scene as? UIWindowScene)?.keyWindow?.rootViewController?.presentedViewController != nil
        }
    }
}
