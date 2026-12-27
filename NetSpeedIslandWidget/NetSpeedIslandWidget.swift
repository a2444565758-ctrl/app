import ActivityKit
import SwiftUI
import WidgetKit

struct NetSpeedIslandWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NetSpeedAttributes.self) { context in
            if context.attributes.isBackup == true {
                // 双活动实验用的备用活动：锁屏只留一条极简占位，避免出现两张重复卡片
                Text(" ")
                    .font(.system(size: 8))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("灵动岛网速")
                        .font(.caption)
                        .foregroundStyle(.secondary)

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
            }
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
                    Text("累计 ↓\(context.state.totalDown)  ↑\(context.state.totalUp)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } compactLeading: {
                Image(systemName: "arrow.down")
                    .font(.caption2)
            } compactTrailing: {
                Text(context.state.downCompact.isEmpty ? context.state.down : context.state.downCompact)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: 32, alignment: .trailing)
            } minimal: {
                Image(systemName: "arrow.up.arrow.down")
            }
        }
    }
}

@main
struct NetSpeedIslandWidgetBundle: WidgetBundle {
    var body: some Widget {
        NetSpeedIslandWidget()
    }
}
