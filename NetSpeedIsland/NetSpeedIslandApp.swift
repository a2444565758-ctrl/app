import SwiftUI

@main
struct NetSpeedIslandApp: App {
    @StateObject private var service = NetSpeedService()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(service)
        }
    }
}
