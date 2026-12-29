import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct NetSpeedIslandWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NetSpeedAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("灵动岛网速")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    RefreshActivityButton()
                }

                HStack(spacing: 16) {
                    Label(context.state.down, systemImage: "arrow.down")
                    Label(context.state.up, systemImage: "arrow.up")
                }
                .font(.headline.monospacedDigit())

                Text("\(context.state.iface) · 累计 ↓\(context.state.totalDown) ↑\(context.state.totalUp)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .activityBackgroundTint(Color.black.opacity(0.45))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.state.down, systemImage: "arrow.down")
                        .font(.caption.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Label(context.state.up, systemImage: "arrow.up")
                        .font(.caption.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.iface)
                        .font(.caption2)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 8) {
                        Text("累计 ↓\(context.state.totalDown)  ↑\(context.state.totalUp)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        RefreshActivityButton()
                    }
                }
            }             compactLeading: {
                // 只放小小的下行速率；固定 22pt 宽 + 自动缩字，数值再大也不撑长灵动岛，不挡运营商信号格；右侧留空
                Text(context.state.downCompactPerSecond)
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color(red: 0.36, green: 0.92, blue: 0.96))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: 22, alignment: .leading)
            } compactTrailing: {
                EmptyView()
            } minimal: {
                Image(systemName: "arrow.up.arrow.down")
            }
        }
    }
}

/// 灵动岛展开区 / 锁屏卡片上的「刷新」小按钮：
/// 点一下由系统在后台唤醒 App 采样一次并更新灵动岛，不用打开 App
private struct RefreshActivityButton: View {
    var body: some View {
        Button(intent: RefreshLiveActivityIntent()) {
            HStack(spacing: 3) {
                Image(systemName: "arrow.clockwise")
                Text("刷新")
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.white.opacity(0.18), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

@main
struct NetSpeedIslandWidgetBundle: WidgetBundle {
    var body: some Widget {
        NetSpeedIslandWidget()
    }
}
