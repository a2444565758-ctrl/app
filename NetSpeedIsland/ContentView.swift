import SwiftUI

struct ContentView: View {
    @EnvironmentObject var service: NetSpeedService

    var body: some View {
        VStack(spacing: 22) {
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

            Toggle(
                "后台保活（耗电，需定位权限）",
                isOn: Binding(
                    get: { service.keepAlive },
                    set: { service.setKeepAlive($0) }
                )
            )
            .font(.subheadline)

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

            Spacer()
        }
        .padding()
    }
}
