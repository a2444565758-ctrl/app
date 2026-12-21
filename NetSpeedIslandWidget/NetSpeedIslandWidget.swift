import ActivityKit
import SwiftUI
import WidgetKit

struct NetSpeedIslandWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NetSpeedAttributes.self) { context in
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
