import DayGridCore
import SwiftUI

/// 달력 머리 줄 아래에 고정하는 남은 할일 배너(사용자 요청 2026-12-31: 지나칠 수 없게).
/// 닫는 버튼을 두지 않는다. 남은 할일을 모두 끝내거나 미뤄야 사라진다. 누르면 남은 할일 목록이 열린다.
struct PendingTaskBanner: View {
    let pendingTasks: PendingTasks
    let onShow: () -> Void

    var body: some View {
        Button(action: onShow) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill")
                    .accessibilityHidden(true)
                Text(pendingTasks.bannerText)
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(pendingTasks.count)))
                    .animation(.snappy, value: pendingTasks.count)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .accessibilityHidden(true)
            }
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(DayStyle.pendingTaskColor, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
        .padding(.bottom, 6)
        .accessibilityHint("남은 할일 목록을 엽니다")
        .accessibilityIdentifier("pending.banner")
    }
}
