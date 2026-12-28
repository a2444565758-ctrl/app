import Foundation

/// 灵动岛「刷新」按钮在主 App 里的真实实现：
/// 先打标记（避免进程被按钮唤醒时启动清理误删待刷新的活动），再现场采样并更新灵动岛。
enum IntentRefreshAction {
    @MainActor
    static func performRefresh() async {
        IntentLaunchContext.launchedForRefreshIntent = true
        await NetSpeedService.shared.refreshFromButton()
    }
}
