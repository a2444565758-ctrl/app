import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject var service: NetSpeedService

    // 诊断面板展开时才构建诊断文本，收起时避免每秒刷新主界面
    @State private var diagExpanded = false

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

                    Toggle(
                        "后台保活（定位 + 静音，较省电）",
                        isOn: Binding(
                            get: { service.keepAlive },
                            set: { service.setKeepAlive($0) }
                        )
                    )
                    .font(.subheadline)

                    Toggle(
                        "双活动轮换（实验：每 6 分钟主/备切换，锁屏多一条空占位）",
                        isOn: Binding(
                            get: { service.dualActivity },
                            set: { service.setDualActivity($0) }
                        )
                    )
                    .font(.footnote)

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
                            Text("5 秒").tag(5.0)
                            Text("10 秒").tag(10.0)
                        }
                        .pickerStyle(.segmented)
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
    }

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

            HStack(spacing: 10) {
                statCard(title: "今日", down: service.todayDown, up: service.todayUp)
                statCard(title: "本月", down: service.monthDown, up: service.monthUp)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("今日按网络")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                netRow(name: "Wi-Fi", down: service.todayWiFiDown, up: service.todayWiFiUp)
                netRow(name: "蜂窝", down: service.todayCellDown, up: service.todayCellUp)
            }

            Text("按 App 分类：iOS 不越狱无法读取，仅能按网络区分")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .background(Color.secondary.opacity(0.08))
        .cornerRadius(12)
    }

    private func statCard(title: String, down: UInt64, up: UInt64) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("↓ \(fmt(down))")
                .font(.title3)
                .monospacedDigit()
            Text("↑ \(fmt(up))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.secondary.opacity(0.1))
        .cornerRadius(8)
    }

    private func netRow(name: String, down: UInt64, up: UInt64) -> some View {
        HStack {
            Text(name)
                .font(.subheadline)
            Spacer()
            Text("↓ \(fmt(down))  ↑ \(fmt(up))")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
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
}
