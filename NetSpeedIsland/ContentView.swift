import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject var service: NetSpeedService

    var body: some View {
        ZStack {
            PiPSourceView { service.setPiPSourceView($0) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)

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
                        "后台保活（0.1pt 隐藏小窗 + 静音）",
                        isOn: Binding(
                            get: { service.keepAlive },
                            set: { service.setKeepAlive($0) }
                        )
                    )
                    .font(.subheadline)

                    Text("画中画：\(service.pipStatus)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    DisclosureGroup("诊断信息（可复制）") {
                        Text(service.diagnosticText)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("复制诊断信息") {
                            UIPasteboard.general.string = service.diagnosticText
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                    .font(.subheadline)

                    Button(service.isRunning ? "停止监控" : "开始监控") {
                        if service.isRunning {
                            service.stop()
                        } else {
                            service.start()
                            service.startPiP()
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

/// 提供一个在视图层级中的 UIView，作为 VideoCall PiP 的 activeVideoCallSourceView
struct PiPSourceView: UIViewRepresentable {
    let onReady: (UIView) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        view.backgroundColor = .clear
        view.isOpaque = false
        view.layer.backgroundColor = UIColor.clear.cgColor
        view.layer.isOpaque = false
        view.alpha = 0.01
        DispatchQueue.main.async { onReady(view) }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
