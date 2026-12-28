import SwiftUI

@main
struct NetSpeedIslandApp: App {
    // 与灵动岛「刷新」按钮的 App Intent 共用同一个服务实例
    @StateObject private var service = NetSpeedService.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(service)
        }
    }
}
