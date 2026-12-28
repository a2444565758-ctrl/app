import AppIntents

/// 进程启动场景标记：是否由灵动岛上的「刷新」按钮（LiveActivityIntent）在后台唤醒。
/// 按钮唤醒时保留已有实时活动、也不自动开保活，只做一次现场采样并更新灵动岛。
enum IntentLaunchContext {
    static var launchedForRefreshIntent = false
}

/// 灵动岛展开视图 / 锁屏卡片上的「刷新」按钮：
/// 点一下由系统在后台唤醒 App 进程执行，现场采样约 1 秒并立刻更新灵动岛，不需要打开 App。
/// 扩展里只需要这个类型声明；实际逻辑只编译进主 App。
struct RefreshLiveActivityIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "刷新灵动岛网速"
    static var description = IntentDescription("立即采样一次网速并刷新灵动岛显示，不用打开 App。")
    static var isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        IntentLaunchContext.launchedForRefreshIntent = true
        await NetSpeedService.shared.refreshFromButton()
        #endif
        return .result()
    }
}
