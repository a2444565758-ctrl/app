import Foundation

/// 灵动岛「刷新」按钮在 Widget 扩展里的占位实现：
/// 只为了让 RefreshLiveActivityIntent 能在扩展里编译；实际点按由系统在主 App 进程里执行。
enum IntentRefreshAction {
    @MainActor
    static func performRefresh() async {}
}
