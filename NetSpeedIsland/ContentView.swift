import Combine
import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject var service: NetSpeedService

    // 诊断面板展开时才构建诊断文本，收起时避免每秒刷新主界面
    @State private var diagExpanded = false
    // 电池信息：只在进入主页 / 回到前台 / 手动点刷新时读取，不常驻定时器
    @StateObject private var battery = BatteryMonitor()

    var body: some View {
        ScrollView {
                VStack(spacing: 20) {
                    Text("灵动岛网速监控")
                        .font(.title2)

                    HStack(spacing: 24) {
                        Label(service.downText, systemImage: "arrow.down")
                        Label(service.upText, systemImage: "arrow.up")
                    }
                    .font(.title3.monospacedDigit())

                    Text("当前接口：\(service.ifaceName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    statsSection

                    batterySection

                    Toggle(
                        "后台保活（定位 + 静音，较省电）",
                        isOn: Binding(
                            get: { service.keepAlive },
                            set: { service.setKeepAlive($0) }
                        )
                    )
                    .font(.subheadline)

                    Toggle(
                        "画中画小窗保活（贴边小窗显示网速，实验）",
                        isOn: Binding(
                            get: { service.pipEnabled },
                            set: { service.setPiPKeepAlive($0) }
                        )
                    )
                    .font(.subheadline)

                    if service.pipEnabled, service.pipSourceView != nil {
                        Text("开启后会立即弹出 132×36 的悬浮小窗（深色胶囊，显示 ↓ 下行网速）并全程常驻：在桌面和其他 App 里会贴在屏幕边缘，可拖动；同时尝试用私有适配写入并存类型 6。被系统关掉会自动重启，关闭开关即停止。此开关依赖系统内部接口，仅实验用。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("后台刷新间隔（前台固定 1 秒）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker(
                            "后台刷新间隔",
                            selection: Binding(
                                get: { service.bgInterval },
                                set: { service.setBgInterval($0) }
                            )
                        ) {
                            Text("2 秒").tag(2.0)
                            Text("3 秒").tag(3.0)
                            Text("4 秒").tag(4.0)
                            Text("5 秒").tag(5.0)
                            Text("10 秒").tag(10.0)
                        }
                        .pickerStyle(.segmented)
                        Text("2 秒档约 12 分钟后灵动岛会变慢（3 秒更短），可长按灵动岛→刷新 恢复；长期挂机建议 4 秒以上。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    DisclosureGroup("诊断信息（可复制）", isExpanded: $diagExpanded) {
                        Button {
                            UIPasteboard.general.string = service.diagnosticText
                        } label: {
                            Label("复制诊断信息", systemImage: "doc.on.doc")
                        }
                        .font(.caption)
                        .buttonStyle(.borderedProminent)
                        .padding(.bottom, 4)

                        Text(service.diagnosticText)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.subheadline)
                    .onChange(of: diagExpanded) { _, expanded in
                        service.setDiagnosticsVisible(expanded)
                    }

                    Button(service.isRunning ? "停止监控" : "开始监控") {
                        if service.isRunning {
                            service.stop()
                        } else {
                            service.start()
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    Text(service.statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            .padding()
        }
        // 画中画内联源固定挂在页面底层，避免随列表滚动移出屏幕导致画中画被系统停掉
        .background(alignment: .topLeading) {
            if service.pipEnabled, let previewView = service.pipSourceView {
                PiPSourcePreview(view: previewView)
                    .frame(width: 44, height: 44)
                    .opacity(0.01)
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            service.resumePiPIfNeeded()
            battery.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            battery.refresh()
        }
    }

    // MARK: - 电池

    private var batterySection: some View {
        let s = battery.snapshot
        return cardBox {
            HStack {
                Text("电池")
                    .font(.headline)
                Spacer()
                Button {
                    battery.refresh()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                        .font(.caption)
                }
            }
            if let err = s.errorText {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let dbg = s.debugText {
                Text("调试: \(dbg)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            batteryRow("当前电池容量", mAhText(s.currentCapacity))
            batteryRow("设计最大容量", mAhText(s.designCapacity))
            batteryRow("有效最大容量", maxCapacityText(s))
            batteryRow("充电周期", s.cycleCount.map { "\($0) 次" } ?? "—")
            Divider()
            batteryRow("当前电压", s.voltageMv.map { "\($0) mV" } ?? "—")
            batteryRow("当前电流", s.amperageMa.map { "\($0) mA" } ?? "—")
            batteryRow("当前充电功率", wattsText(s))
            batteryRow("电池温度", s.temperatureC.map { String(format: "%.1f °C", $0) } ?? "—")
        }
    }

    private func mAhText(_ v: Int?) -> String {
        guard let v else { return "—" }
        return "\(v) mAh"
    }

    private func maxCapacityText(_ s: BatterySnapshot) -> String {
        guard let v = s.maxCapacity else { return "—" }
        if let delta = s.healthDeltaPercent {
            return "\(v) mAh (\(String(format: "%+.1f", delta))%)"
        }
        return "\(v) mAh"
    }

    private func wattsText(_ s: BatterySnapshot) -> String {
        guard let w = s.chargingWatts else { return "—" }
        if w <= 0.05 { return s.isCharging ? "0.0 W" : "未充电" }
        return String(format: "%.1f W", w)
    }

    private func batteryRow(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.footnote.monospacedDigit())
        }
    }

    // MARK: - 流量统计

    private var statsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("流量统计")
                    .font(.headline)
                Spacer()
                Text("本机累计")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            todayCard
            monthCard
            weekCard
            monthsCard

            Text("按 App 分类：iOS 不越狱无法读取，仅能按网络区分 · 每日保留 90 天、月份保留 24 个月")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var todayCard: some View {
        cardBox {
            Text("今日")
                .font(.subheadline.weight(.semibold))
            totalRow(down: service.todayDown, up: service.todayUp)
            netRow(icon: "wifi", color: .blue, name: "Wi-Fi",
                   down: service.todayWiFiDown, up: service.todayWiFiUp)
            netRow(icon: "antenna.radiowaves.left.and.right", color: .green, name: "蜂窝",
                   down: service.todayCellDown, up: service.todayCellUp)
        }
    }

    private var monthCard: some View {
        let wifi = service.monthWiFiDown + service.monthWiFiUp
        let cell = service.monthCellDown + service.monthCellUp
        let total = wifi + cell
        let days = UInt64(service.monthDayCount)
        let avgDown = service.monthDown / days
        let avgUp = service.monthUp / days
        return cardBox {
            HStack(alignment: .firstTextBaseline) {
                Text("本月")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("日均 ↓ \(fmt(avgDown))  ↑ \(fmt(avgUp))（按 \(days) 天）")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            totalRow(down: service.monthDown, up: service.monthUp)
            netRow(icon: "wifi", color: .blue, name: "Wi-Fi",
                   down: service.monthWiFiDown, up: service.monthWiFiUp)
            netRow(icon: "antenna.radiowaves.left.and.right", color: .green, name: "蜂窝",
                   down: service.monthCellDown, up: service.monthCellUp)
            ratioBar(wifi: wifi, cell: cell, total: total)
        }
    }

    private var weekCard: some View {
        let days = service.recentDays(7)
        let maxDown = max(1, days.map { $0.totals.down }.max() ?? 0)
        let sumDown = days.reduce(UInt64(0)) { $0 + $1.totals.down }
        return cardBox {
            HStack(alignment: .firstTextBaseline) {
                Text("近 7 天")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("下行合计 \(fmt(sumDown))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(days) { day in
                    VStack(spacing: 3) {
                        Text(shortFmt(day.totals.down))
                            .font(.system(size: 8))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .frame(height: 10)
                        GeometryReader { geo in
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(day.isToday ? Color.blue : Color.blue.opacity(0.4))
                                    .frame(height: max(3, geo.size.height * CGFloat(Double(day.totals.down) / Double(maxDown))))
                            }
                        }
                        .frame(height: 44)
                        Text(day.label)
                            .font(.system(size: 9, weight: day.isToday ? .semibold : .regular))
                            .foregroundStyle(day.isToday ? Color.primary : Color.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var monthsCard: some View {
        let months = service.monthlyUsage
        return cardBox {
            Text("历史月份")
                .font(.subheadline.weight(.semibold))
            if months.isEmpty {
                Text("暂无记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(months) { m in
                    if m.id != months.first?.id { Divider() }
                    HStack(alignment: .center) {
                        Text(m.label)
                            .font(.footnote.weight(m.isCurrent ? .semibold : .regular))
                        if m.isCurrent {
                            Text("当前")
                                .font(.system(size: 9, weight: .medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.blue.opacity(0.14))
                                .foregroundStyle(.blue)
                                .clipShape(Capsule())
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("↓ \(fmt(m.totals.down))")
                                .font(.footnote)
                                .monospacedDigit()
                            Text("↑ \(fmt(m.totals.up))")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 统计小组件

    private func cardBox<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.secondary.opacity(0.09))
        .cornerRadius(14)
    }

    private func totalRow(down: UInt64, up: UInt64) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Image(systemName: "arrow.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.blue)
                Text(fmt(down))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            }
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Image(systemName: "arrow.up")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(fmt(up))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private func netRow(icon: String, color: Color, name: String, down: UInt64, up: UInt64) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(color)
                .frame(width: 18, alignment: .center)
            Text(name)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
            Text("↓ \(fmt(down))")
                .font(.footnote)
                .monospacedDigit()
            Text("↑ \(fmt(up))")
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    private func ratioBar(wifi: UInt64, cell: UInt64, total: UInt64) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.16))
                    if total > 0 {
                        HStack(spacing: 1) {
                            if wifi > 0 {
                                Rectangle()
                                    .fill(Color.blue)
                                    .frame(width: max(2, geo.size.width * CGFloat(Double(wifi) / Double(total)) - (cell > 0 ? 1 : 0)))
                            }
                            if cell > 0 {
                                Rectangle()
                                    .fill(Color.green)
                            }
                        }
                    }
                }
            }
            .frame(height: 8)
            .clipShape(Capsule())

            HStack(spacing: 14) {
                HStack(spacing: 4) {
                    Circle().fill(Color.blue).frame(width: 6, height: 6)
                    Text("Wi-Fi \(pct(wifi, total))")
                }
                HStack(spacing: 4) {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text("蜂窝 \(pct(cell, total))")
                }
                Spacer(minLength: 0)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }

    // MARK: - 格式化

    private func pct(_ v: UInt64, _ total: UInt64) -> String {
        guard total > 0 else { return "0%" }
        return "\(Int((Double(v) / Double(total) * 100).rounded()))%"
    }

    private func fmt(_ bytes: UInt64) -> String {
        let b = Double(bytes)
        if b < 1024 * 1024 {
            return String(format: "%.0f KB", b / 1024)
        }
        if b < 1024 * 1024 * 1024 {
            return String(format: "%.1f MB", b / 1024 / 1024)
        }
        return String(format: "%.2f GB", b / 1024 / 1024 / 1024)
    }

    private func shortFmt(_ bytes: UInt64) -> String {
        if bytes == 0 { return "0" }
        let b = Double(bytes)
        if b < 1024 * 1024 {
            return String(format: "%.0fK", b / 1024)
        }
        if b < 1024 * 1024 * 1024 {
            return String(format: "%.1fM", b / 1024 / 1024)
        }
        return String(format: "%.1fG", b / 1024 / 1024 / 1024)
    }
}
