import ActivityKit
import AVFoundation
import Combine
import CoreLocation
import Foundation
import Network
import SwiftUI
import UIKit

/// 一段时间内按网络分开的流量合计
struct TrafficTotals: Codable, Equatable {
    var wDown: UInt64 = 0
    var wUp: UInt64 = 0
    var cDown: UInt64 = 0
    var cUp: UInt64 = 0

    var down: UInt64 { wDown + cDown }
    var up: UInt64 { wUp + cUp }
    var total: UInt64 { down + up }
}

/// 主页「近 7 天」柱子的一项
struct DayUsage: Identifiable {
    let key: String          // yyyy-MM-dd
    let date: Date
    let label: String        // 周一…周日 / 今天
    let totals: TrafficTotals
    let isToday: Bool
    var id: String { key }
}

/// 主页「历史月份」列表的一项
struct MonthUsage: Identifiable {
    let key: String          // yyyy-MM
    let label: String        // 2026年12月
    let totals: TrafficTotals
    let isCurrent: Bool
    var id: String { key }
}

final class NetSpeedService: NSObject, ObservableObject, CLLocationManagerDelegate {
    /// 全局单例：界面与灵动岛「刷新」按钮的 App Intent 共用
    static let shared = NetSpeedService()

    @Published var downText: String = "0 B/s"
    @Published var upText: String = "0 B/s"
    @Published var ifaceName: String = "—"
    @Published var isRunning: Bool = false
    @Published var keepAlive: Bool = false
    // 后台提交间隔（秒），可调 2 / 3 / 4 / 5 / 10；默认 4 秒（2 秒档约 12 分钟后灵动岛会被系统降频变慢）
    @Published var bgInterval: Double = 4.0
    // 画中画保活（实验）：VideoCall 0.1pt 隐藏 + 私有并存适配，尝试与灵动岛共存
    @Published var pipEnabled: Bool = false
    @Published var statusMessage: String = "尚未启动"
    @Published var diagnosticText: String = "尚未开始"

    // 画中画保活的控制器
    private var pipController: VideoCallPiPKeepAliveController?
    private var pipPossible: Bool { pipController?.isPossible ?? false }
    private var pipActive: Bool { pipController?.isActive ?? false }
    private var pipLastError: String { pipController?.lastError ?? "" }
    private var pipPrivateNote: String { pipController?.privateNote ?? "未启动" }
    var pipSourceView: PiPSourceView? { pipController?.sourceView }
    var pipTriggerSourceView: PiPSourceView? { pipController?.triggerSourceView }
    /// 主小窗是否已缩到 1pt 隐藏
    var pipFloatHidden: Bool { pipController?.isFloatHidden ?? false }

    private var tickCount: Int = 0
    private var updateCount: Int = 0
    private var lastUpdateAt: Date = .distantPast
    private var lastSubmittedCompact: String = ""

    // 后台存活诊断：后台期间 tick 计数与时长
    private var bgTicks: Int = 0
    private var bgEnteredAt: Date?
    private var lastBgSeconds: TimeInterval = 0

    // 后台更新诊断：提交/完成次数、单次延迟、两次完成之间的最大间隔
    private var bgSubmitCount: Int = 0
    private var bgDoneCount: Int = 0
    private var lastUpdateLatencyMs: Double = -1
    private var lastBgDoneAt: Date?
    private var maxBgDoneGap: TimeInterval = 0

    // 诊断可见性（由界面「诊断信息」展开/收起设置）：收起时不构建诊断文本，省掉每秒一次的界面刷新
    var diagnosticsVisible: Bool = false

    // 最近 5 分钟滚动日志（仅内存，按时间窗口 + 条数上限淘汰）
    private struct LogEntry { let at: Date; let text: String }
    private var logEntries: [LogEntry] = []
    private let logWindow: TimeInterval = 300
    private let logMaxCount = 700
    private let detailDisplayCount = 80
    private lazy var logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // 慢提交记录：单次 update 完成耗时 ≥ 3 秒（系统限流信号），永久保留最近 12 条
    private var slowEntries: [String] = []
    private let slowThresholdMs: Double = 3000
    private let slowMaxCount = 12

    // 后台摘要：每 30 秒一条，保留 2 小时（240 条），长后台也能看时间线
    private var digestEntries: [LogEntry] = []
    private let digestInterval: TimeInterval = 30
    private let digestMaxCount = 240
    private var lastDigestAt: Date = .distantPast
    private var digestSubmits = 0
    private var digestSkips = 0
    private var digestMaxLatencyMs: Double = 0

    // 额度节省：灵动岛要显示的内容完全没变时不提交 update；回前台时重建活动刷新系统配额
    private var lastSubmittedKey: String = ""
    private var skipUpdateCount: Int = 0
    private var recreateCount: Int = 0
    private var manualRefreshCount: Int = 0
    private var manualRebuildOK: Int = 0
    private var manualRebuildFail: Int = 0
    private var lastState: NetSpeedAttributes.ContentState?

    // 旧活动清理：强杀 App 后遗留的实时活动会留在灵动岛/锁屏，须在启动/开始时清掉
    private var orphanCleanupCount: Int = 0
    // 本次活动统一用更高的相关性分数，压过任何漏网的旧活动（旧版停在 1.0）
    private let activeRelevanceScore: Double = 2.0
    // 后台停留不足该秒数时不重建活动，避免频繁切换 App 造成反复重建
    private let minBackgroundForRecreate: TimeInterval = 30

    // 自动重建（实验）：后台到点重建活动，在系统限流前重新拿额度（2 秒档实测约 10 分钟变慢，所以提前 2 分钟）
    private var autoRebuildCount: Int = 0
    private var autoRebuildFailCount: Int = 0
    private var autoRebuildAt: Date?
    private var autoRebuildInterval: TimeInterval {
        switch bgInterval {
        case ..<2.5: return 8 * 60
        case ..<3.5: return 12 * 60
        case ..<4.5: return 25 * 60
        case ..<6.0: return 35 * 60
        default: return 60 * 60
        }
    }

    // 自愈与挂起诊断
    private var selfHealCount: Int = 0
    private var suspendCount: Int = 0
    private var lastTickAt: Date = .distantPast

    // 后台定位保活（低精度，仅用于让进程在后台存活）
    private let locationManager = CLLocationManager()
    private var locationUpdatesCount: Int = 0
    private var locationUpdating: Bool = false
    private var didPromptAlways: Bool = false

    // 今日 / 本月统计（按网络分开）
    @Published var todayWiFiDown: UInt64 = 0
    @Published var todayWiFiUp: UInt64 = 0
    @Published var todayCellDown: UInt64 = 0
    @Published var todayCellUp: UInt64 = 0
    @Published var monthWiFiDown: UInt64 = 0
    @Published var monthWiFiUp: UInt64 = 0
    @Published var monthCellDown: UInt64 = 0
    @Published var monthCellUp: UInt64 = 0

    var todayDown: UInt64 { todayWiFiDown + todayCellDown }
    var todayUp: UInt64 { todayWiFiUp + todayCellUp }
    var monthDown: UInt64 { monthWiFiDown + monthCellDown }
    var monthUp: UInt64 { monthWiFiUp + monthCellUp }

    // 历史统计：每日保留 90 天、每月保留 24 个月（JSON 存在 UserDefaults）
    // 当天/当月的实时值仍以 today*/month* 累加器为准，历史里只存已归档和最近一次落盘的值
    private var dailyHistory: [String: TrafficTotals] = [:]
    private var monthlyHistory: [String: TrafficTotals] = [:]
    private let dailyHistoryLimit = 90
    private let monthlyHistoryLimit = 24

    private var activity: Activity<NetSpeedAttributes>?
    private var timer: Timer?
    private var lastWifi: (UInt64, UInt64) = (0, 0)
    private var lastCell: (UInt64, UInt64) = (0, 0)
    private var totalStartWifi: (UInt64, UInt64) = (0, 0)
    private var totalStartCell: (UInt64, UInt64) = (0, 0)
    private var statsReady = false

    // 灵动岛更新节流：前台每次 tick 更新，后台 2 秒保底
    private var lastActivityUpdate: Date = .distantPast

    // 优化3 峰值保持：读到 0 时保留上一个速度最多 2 秒
    private var lastNonZeroDown: UInt64 = 0
    private var lastNonZeroUp: UInt64 = 0
    private var lastNonZeroAt: Date = .distantPast

    // 优化2 写盘降频：内存累加，最多每 5 秒落盘一次
    private var lastSaveAt: Date = .distantPast
    private var isDirty = false

    // 优化1 后台降频：前台 1 秒，后台 2 秒
    private var isBackground = false

    private let monitor = NWPathMonitor()
    private let pathQueue = DispatchQueue(label: "NetSpeedIsland.path")

    // 静音音频保活：运行时生成 1 秒静音 wav，无限循环播放
    private var audioPlayer: AVAudioPlayer?

    override init() {
        super.init()

        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                if path.usesInterfaceType(.wifi) {
                    self?.ifaceName = "Wi-Fi"
                } else if path.usesInterfaceType(.cellular) {
                    self?.ifaceName = "蜂窝"
                } else if path.usesInterfaceType(.wiredEthernet) {
                    self?.ifaceName = "以太网"
                } else {
                    self?.ifaceName = "其他"
                }
            }
        }
        monitor.start(queue: pathQueue)
        loadStats()

        // 后台保活默认开启，并记住用户上次的开关选择
        let savedKeepAlive = (UserDefaults.standard.object(forKey: "ns.keepAlive") as? Bool) ?? true
        keepAlive = savedKeepAlive
        // 画中画保活：记住开关；控制器提前建好，界面里开启时直接挂预览
        pipEnabled = (UserDefaults.standard.object(forKey: "ns.pipKeepAlive") as? Bool) ?? false
        if pipEnabled, VideoCallPiPKeepAliveController.isSupported {
            setupPiPController()
        }
        // 默认档位调整为 4 秒：旧版本保存过档位的也一次性切到 4 秒，之后仍记住用户选择
        if !UserDefaults.standard.bool(forKey: "ns.bgIntervalDefault4Applied") {
            bgInterval = 4.0
            UserDefaults.standard.set(4.0, forKey: "ns.bgInterval")
            UserDefaults.standard.set(true, forKey: "ns.bgIntervalDefault4Applied")
        } else if let savedInterval = UserDefaults.standard.object(forKey: "ns.bgInterval") as? Double, savedInterval > 0 {
            bgInterval = savedInterval
        }

        // 定位保活初始化：低精度、仅维持后台运行
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        // 不按距离过滤：静止时也要持续收到定位回调，避免无回调时进程被系统挂起
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.activityType = .other

        // 若进程是被灵动岛「刷新」按钮从后台唤醒的：不自动开保活，也不清理现有活动（正等着被刷新）
        let launchedForIntent = IntentLaunchContext.launchedForRefreshIntent
        if savedKeepAlive && !launchedForIntent {
            startSilentAudio()
            startLocationKeepAlive()
        }

        // 启动时清掉上次进程遗留的实时活动（强杀 App 后它不会自动消失）
        if !launchedForIntent {
            cleanupOrphanActivities(keeping: [], reason: "启动")
        }

        // 优化1：监听前后台切换，动态调整采样间隔并在切后台时落盘
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )

        // 音频被打断（来电、其他 App 播放）后自动恢复静音循环，保证保活不断
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )

        // 音频会话被系统重置 / 路由变化时自愈
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMediaServicesReset),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )

        // 低电量模式切换记入日志（系统对低电量下的后台刷新更严格）
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(powerStateDidChange),
            name: .NSProcessInfoPowerStateDidChange,
            object: nil
        )

        // 锁屏 / 解锁事件记入日志（判断卡顿是否与熄屏锁定相关）
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(deviceWillLock),
            name: UIApplication.protectedDataWillBecomeUnavailableNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(deviceDidUnlock),
            name: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil
        )
    }

    // 系统会连发两次锁屏/解锁通知，0.5 秒内的重复只记一条
    private var lastLockEventAt: Date = .distantPast

    private func recordLockEvent(_ text: String) {
        let now = Date()
        if now.timeIntervalSince(lastLockEventAt) < 0.5 { return }
        lastLockEventAt = now
        recordEvent(text)
        refreshDiagnostics()
    }

    @objc private func deviceWillLock() {
        DispatchQueue.main.async { [weak self] in self?.recordLockEvent("锁屏") }
    }

    @objc private func deviceDidUnlock() {
        DispatchQueue.main.async { [weak self] in self?.recordLockEvent("解锁") }
    }

    private func clock(_ date: Date) -> String {
        logTimeFormatter.string(from: date)
    }

    private func appendSlow(_ line: String) {
        slowEntries.append(line)
        if slowEntries.count > slowMaxCount {
            slowEntries.removeFirst(slowEntries.count - slowMaxCount)
        }
    }

    // 后台摘要：每 30 秒汇总一次上一时段的提交/跳过/最慢延迟
    private func digestTick(_ now: Date) {
        guard lastDigestAt != .distantPast else {
            lastDigestAt = now
            return
        }
        guard now.timeIntervalSince(lastDigestAt) >= digestInterval else { return }
        let elapsed = bgEnteredAt.map { now.timeIntervalSince($0) } ?? 0
        let slowText: String
        if digestMaxLatencyMs >= 1000 {
            slowText = String(format: "最慢%.1fs", digestMaxLatencyMs / 1000)
        } else {
            slowText = String(format: "最慢%.0fms", digestMaxLatencyMs)
        }
        let lp = ProcessInfo.processInfo.isLowPowerModeEnabled ? " 低电量开" : ""
        let aid = activity.map { String($0.id.prefix(4)) } ?? "-"
        let line = "\(clock(now)) 后台+\(String(format: "%.1f", elapsed / 60))分 提交+\(digestSubmits) 跳过+\(digestSkips) \(slowText)\(lp) 活动=\(aid)"
        digestEntries.append(LogEntry(at: now, text: line))
        if digestEntries.count > digestMaxCount {
            digestEntries.removeFirst(digestEntries.count - digestMaxCount)
        }
        digestSubmits = 0
        digestSkips = 0
        digestMaxLatencyMs = 0
        lastDigestAt = now
    }

    @objc private func powerStateDidChange() {
        recordEvent("低电量模式 = \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "开" : "关")")
        refreshDiagnostics()
    }

    // MARK: - 最近 5 分钟滚动日志

    private func appendLog(_ text: String) {
        let now = Date()
        logEntries.append(LogEntry(at: now, text: "\(logTimeFormatter.string(from: now)) \(text)"))
        pruneLog(now)
    }

    // 关键事件时间线：保留 2 小时 / 最多 120 条，不随 5 分钟明细滚掉（进后台/回前台/锁屏/解锁/低电量/重建/自愈/挂起…）
    private var eventEntries: [LogEntry] = []
    private let eventWindow: TimeInterval = 7200
    private let eventMaxCount = 120

    private func recordEvent(_ text: String) {
        let now = Date()
        appendLog(text)
        eventEntries.append(LogEntry(at: now, text: "\(logTimeFormatter.string(from: now)) \(text)"))
        pruneEvents(now)
    }

    private func pruneEvents(_ now: Date) {
        if let firstValid = eventEntries.firstIndex(where: { now.timeIntervalSince($0.at) <= eventWindow }) {
            if firstValid > 0 { eventEntries.removeFirst(firstValid) }
        } else {
            eventEntries.removeAll()
        }
        if eventEntries.count > eventMaxCount {
            eventEntries.removeFirst(eventEntries.count - eventMaxCount)
        }
    }

    private func pruneLog(_ now: Date) {
        if let firstValid = logEntries.firstIndex(where: { now.timeIntervalSince($0.at) <= logWindow }) {
            if firstValid > 0 { logEntries.removeFirst(firstValid) }
        } else {
            logEntries.removeAll()
        }
        if logEntries.count > logMaxCount {
            logEntries.removeFirst(logEntries.count - logMaxCount)
        }
    }

    func setDiagnosticsVisible(_ visible: Bool) {
        diagnosticsVisible = visible
        if visible { refreshDiagnostics(force: true) }
    }

    // 结束不属于本次监控的遗留实时活动（保留 keepingIDs 里的活动）
    private func cleanupOrphanActivities(keeping keepingIDs: Set<String>, reason: String) {
        let existing = Activity<NetSpeedAttributes>.activities
        let orphans = existing.filter { !keepingIDs.contains($0.id) }
        guard !orphans.isEmpty else { return }
        orphanCleanupCount += orphans.count
        let ids = orphans.map { String($0.id.prefix(4)) }.joined(separator: ",")
        recordEvent("清理遗留活动 \(orphans.count) 个(\(reason)): \(ids)")
        for a in orphans {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private func selfHealAudio(_ reason: String) {
        stopSilentAudio()
        if startSilentAudio() {
            selfHealCount += 1
            recordEvent("自愈: 音频重启(\(reason)) #\(selfHealCount)")
        }
    }

    @objc private func handleMediaServicesReset() {
        guard keepAlive else { return }
        selfHealAudio("媒体服务重置")
        refreshDiagnostics()
    }

    @objc private func handleAudioRouteChange() {
        guard keepAlive, !(audioPlayer?.isPlaying ?? false) else { return }
        selfHealAudio("路由变化")
        refreshDiagnostics()
    }

    @objc private func handleAudioInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        switch type {
        case .began:
            break
        case .ended:
            guard keepAlive else { return }
            // 中断结束后重建静音循环，不严格依赖 shouldResume
            selfHealAudio("中断结束")
        @unknown default:
            break
        }
    }

    @objc private func appDidEnterBackground() {
        isBackground = true
        bgTicks = 0
        bgEnteredAt = Date()
        autoRebuildAt = Date().addingTimeInterval(autoRebuildInterval)
        lastBgDoneAt = nil
        maxBgDoneGap = 0
        // 后台摘要从进入后台重新起表
        lastDigestAt = Date()
        digestSubmits = 0
        digestSkips = 0
        digestMaxLatencyMs = 0
        if keepAlive { startLocationKeepAlive() }
        // 画中画保活：切后台时确保画中画处于活跃状态（照 GlobalRefresh 的做法，常驻不关）
        if pipEnabled, let pip = pipController {
            pip.ensureActive()
        }
        if isRunning { scheduleTimer() }
        if isDirty { saveStats() }
        recordEvent("进入后台")
        refreshDiagnostics()
    }

    @objc private func appDidBecomeActive() {
        var returnedFromBackground = false
        if let entered = bgEnteredAt {
            lastBgSeconds = Date().timeIntervalSince(entered)
            bgEnteredAt = nil
            returnedFromBackground = true
            recordEvent("回前台 (后台停留 \(String(format: "%.1f", lastBgSeconds)) 秒, 后台tick=\(bgTicks))")
        }
        isBackground = false
        autoRebuildAt = nil
        if keepAlive {
            if !(audioPlayer?.isPlaying ?? false) {
                selfHealAudio("回前台")
            }
            if !locationUpdating {
                startLocationKeepAlive()
                selfHealCount += 1
                recordEvent("自愈: 定位重启(回前台) #\(selfHealCount)")
            }
        }
        // 画中画保活：回前台也不关闭（GlobalRefresh 实测是全程常驻），只确保它还活着
        if pipEnabled, let pip = pipController {
            pip.ensureActive()
        }
        // 仅从真实后台返回且停留足够久时重建（下拉通知中心/控制中心只是临时 inactive；短暂切换不重建）
        if isRunning && returnedFromBackground && lastBgSeconds >= minBackgroundForRecreate {
            recreateActivity()
        }
        if isRunning { scheduleTimer() }
        refreshDiagnostics()
    }

    // 回到前台 / 点刷新按钮时重建实时活动：旧活动在后台可能已耗尽展示窗口，重建即重新拿到刷新窗口
    private func recreateActivity(auto: Bool = false) {
        guard isRunning else { return }
        let old = activity
        let fallback = NetSpeedAttributes.ContentState(
            down: "0 B/s", up: "0 B/s", totalDown: "0 B", totalUp: "0 B",
            iface: ifaceName, downCompact: "0"
        )
        let state = lastState ?? fallback
        // 先清掉任何不在本次跟踪中的遗留活动（只保留正在跟踪的这张），再建新、结束旧
        cleanupOrphanActivities(keeping: Set([old?.id].compactMap { $0 }), reason: "重建前")
        do {
            let fresh = try Activity.request(
                attributes: NetSpeedAttributes(),
                content: .init(state: state, staleDate: nil, relevanceScore: activeRelevanceScore),
                pushType: nil
            )
            activity = fresh
            lastSubmittedKey = stateKey(state)
            lastActivityUpdate = Date()
            if auto {
                autoRebuildCount += 1
                recordEvent("自动重建 #\(autoRebuildCount) 活动=\(String(fresh.id.prefix(4)))")
            } else {
                recreateCount += 1
                recordEvent("重建活动 #\(recreateCount) 活动=\(String(fresh.id.prefix(4)))")
            }
            if let old { Task { await old.end(nil, dismissalPolicy: .immediate) } }
        } catch {
            if auto {
                autoRebuildFailCount += 1
                // 后台被拒时不频繁重试，2 分钟后再试一次
                autoRebuildAt = Date().addingTimeInterval(120)
                recordEvent("自动重建失败: \(error.localizedDescription)")
                appendLog("自动重建失败: \(error.localizedDescription)")
            } else {
                statusMessage = "重建实时活动失败：\(error.localizedDescription)"
                recordEvent("重建活动失败: \(error.localizedDescription)")
            }
        }
    }

    /// 后台到点自动重建（实验）：验证 PiP 保活状态下后台能否直接 Activity.request
    private func attemptAutoRebuild() {
        autoRebuildAt = Date().addingTimeInterval(autoRebuildInterval)
        guard isRunning, isBackground else { return }
        appendLog("自动重建: 触发")
        recreateActivity(auto: true)
        refreshDiagnostics()
    }

    private func stateKey(_ s: NetSpeedAttributes.ContentState) -> String {
        "\(s.down)|\(s.up)|\(s.totalDown)|\(s.totalUp)|\(s.iface)|\(s.downCompact)"
    }

    func start() {
        guard !isRunning else { return }
        if !statsReady {
            lastWifi = readCounters(interface: "en0")
            lastCell = readCounters(interface: "pdp_ip0")
            statsReady = true
            saveStats()
        }
        totalStartWifi = readCounters(interface: "en0")
        totalStartCell = readCounters(interface: "pdp_ip0")

        let state = NetSpeedAttributes.ContentState(
            down: "0 B/s", up: "0 B/s", totalDown: "0 B", totalUp: "0 B",
            iface: ifaceName, downCompact: "0"
        )
        // 灵动岛上只允许存在本次的活动：请求前先清掉全部遗留活动
        cleanupOrphanActivities(keeping: [], reason: "开始监控")
        do {
            activity = try Activity.request(
                attributes: NetSpeedAttributes(),
                content: .init(state: state, staleDate: nil, relevanceScore: activeRelevanceScore),
                pushType: nil
            )
        } catch {
            statusMessage = "启动实时活动失败：\(error.localizedDescription)"
            return
        }
        lastActivityUpdate = Date()
        lastState = state
        lastSubmittedKey = stateKey(state)
        isRunning = true
        recordEvent("开始监控 (保活=\(keepAlive), 活动=\(activity.map { String($0.id.prefix(4)) } ?? "-"), 后台档位=\(Int(bgInterval))秒)")
        let intervalHint = "后台每 \(Int(bgInterval)) 秒更新，变慢可长按灵动岛→刷新"
        statusMessage = keepAlive
            ? "已启动（保活开）：\(intervalHint)。"
            : "已启动（保活关，切后台会停更）：\(intervalHint)。"
        refreshDiagnostics()
        scheduleTimer()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if isDirty { saveStats() }
        let current = activity
        Task { await current?.end(nil, dismissalPolicy: .immediate) }
        activity = nil
        // 结束本次活动后，顺带把不属于它的遗留活动也清掉
        cleanupOrphanActivities(keeping: Set([current?.id].compactMap { $0 }), reason: "停止监控")
        lastState = nil
        lastSubmittedKey = ""
        isRunning = false
        recordEvent("停止监控")
        statusMessage = "已停止"
    }

    func setBgInterval(_ seconds: Double) {
        guard seconds != bgInterval else { return }
        bgInterval = seconds
        UserDefaults.standard.set(seconds, forKey: "ns.bgInterval")
        recordEvent("后台刷新间隔 = \(Int(seconds)) 秒")
        if isRunning && isBackground { scheduleTimer() }
        refreshDiagnostics()
    }

    func setKeepAlive(_ enabled: Bool) {
        keepAlive = enabled
        UserDefaults.standard.set(enabled, forKey: "ns.keepAlive")
        recordEvent("保活开关 = \(enabled ? "开" : "关")")
        if enabled {
            if startSilentAudio() {
                statusMessage = "后台保活已开启：定位 + 静音保活，切到后台仍会更新。"
            }
            startLocationKeepAlive()
        } else {
            stopLocationKeepAlive()
            stopSilentAudio()
            statusMessage = "后台保活已关闭。切到后台后更新与统计会暂停。"
        }
        refreshDiagnostics()
    }

    // MARK: - 画中画保活（实验：VideoCall 0.1pt 隐藏 + 私有并存适配）

    private func setupPiPController() {
        guard VideoCallPiPKeepAliveController.isSupported, pipController == nil else { return }
        let c = VideoCallPiPKeepAliveController()
        c.onEvent = { [weak self] text in
            DispatchQueue.main.async {
                self?.recordEvent(text)
                self?.refreshDiagnostics()
            }
        }
        c.onLog = { [weak self] text in
            DispatchQueue.main.async {
                self?.appendLog("画中画 \(text)")
                self?.refreshDiagnostics()
            }
        }
        c.onStateChange = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.objectWillChange.send()
                self.refreshDiagnostics()
            }
        }
        c.setup()
        pipController = c
    }

    func setPiPKeepAlive(_ enabled: Bool) {
        guard enabled != pipEnabled else { return }
        if enabled {
            guard VideoCallPiPKeepAliveController.isSupported else {
                statusMessage = "此设备不支持画中画，无法使用画中画保活。"
                refreshDiagnostics()
                return
            }
            setupPiPController()
            pipEnabled = true
            UserDefaults.standard.set(true, forKey: "ns.pipKeepAlive")
            recordEvent("画中画保活 = 开")
            // 照 GlobalRefresh：一开启就启动画中画，之后前台/后台全程常驻，只停手动关闭
            pipController?.setWanted(true)
            statusMessage = "画中画保活已开启（实验）：0.1pt 隐藏画中画常驻，并尝试写入并存类型 6。请看灵动岛是否还在。"
        } else {
            pipEnabled = false
            UserDefaults.standard.set(false, forKey: "ns.pipKeepAlive")
            pipController?.shutdown()
            recordEvent("画中画保活 = 关")
            statusMessage = "画中画保活已关闭。"
        }
        refreshDiagnostics()
    }

    /// 界面出现时调用：恢复上次保存的画中画开关并让它常驻
    func resumePiPIfNeeded() {
        guard pipEnabled, let pip = pipController else { return }
        pip.setWanted(true)
    }

    /// 主页按钮：展开小窗（36pt），方便拖到屏幕边缘重新触发并存
    func showPiPFloatingWindow() {
        guard pipEnabled, let pip = pipController else { return }
        pip.showFloating()
        refreshDiagnostics()
    }

    /// 主页按钮：把小窗缩回 1pt 隐藏
    func hidePiPFloatingWindow() {
        guard pipEnabled, let pip = pipController else { return }
        pip.hideFloating()
        refreshDiagnostics()
    }

    // MARK: - 后台定位保活

    func startLocationKeepAlive() {
        guard CLLocationManager.locationServicesEnabled() else {
            statusMessage = "系统定位服务已关闭，定位保活不可用。"
            refreshDiagnostics()
            return
        }
        switch locationManager.authorizationStatus {
        case .notDetermined:
            locationManager.requestAlwaysAuthorization()
        case .authorizedAlways:
            beginLocationUpdates()
        case .authorizedWhenInUse:
            beginLocationUpdates()
            if !didPromptAlways {
                didPromptAlways = true
                locationManager.requestAlwaysAuthorization()
            }
        case .denied, .restricted:
            statusMessage = "定位权限被拒绝：请到 设置 → 隐私与安全性 → 定位服务 中允许本 App「始终允许」。"
        @unknown default:
            break
        }
        refreshDiagnostics()
    }

    private func beginLocationUpdates() {
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.showsBackgroundLocationIndicator = false
        locationManager.startUpdatingLocation()
        locationUpdating = true
    }

    private func stopLocationKeepAlive() {
        locationManager.stopUpdatingLocation()
        locationManager.allowsBackgroundLocationUpdates = false
        locationUpdating = false
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedAlways:
            if keepAlive { beginLocationUpdates() }
            statusMessage = "定位权限已授权（始终允许）：后台保活生效中。"
        case .authorizedWhenInUse:
            if keepAlive {
                beginLocationUpdates()
                if !didPromptAlways {
                    didPromptAlways = true
                    manager.requestAlwaysAuthorization()
                }
            }
            statusMessage = "当前定位权限为「使用期间」：请改成「始终允许」，否则切到后台会停止更新。"
        case .denied, .restricted:
            statusMessage = "定位权限被拒绝：请到 设置 → 隐私与安全性 → 定位服务 中允许本 App「始终允许」。"
        default:
            break
        }
        refreshDiagnostics()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        locationUpdatesCount += locations.count
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let ns = error as NSError
        // 用户拒绝授权由授权回调处理；其他失败（定位暂不可用等）标记后由 tick 自愈重试
        if ns.domain == kCLErrorDomain && ns.code == CLError.denied.rawValue { return }
        locationUpdating = false
        recordEvent("定位失败: \(ns.domain) code=\(ns.code)")
        refreshDiagnostics()
    }

    @discardableResult
    private func startSilentAudio() -> Bool {
        if let player = audioPlayer, player.isPlaying { return true }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let player = try AVAudioPlayer(
                data: makeSilentWavData(),
                fileTypeHint: AVFileType.wav.rawValue
            )
            player.numberOfLoops = -1
            player.prepareToPlay()
            player.play()
            audioPlayer = player
            return true
        } catch {
            statusMessage = "音频保活启动失败：\(error.localizedDescription)"
            return false
        }
    }

    private func stopSilentAudio() {
        audioPlayer?.stop()
        audioPlayer = nil
        try? AVAudioSession.sharedInstance().setActive(false)
    }

    // 运行时生成 1 秒静音 wav（16-bit 单声道），不依赖打包资源
    private func makeSilentWavData() -> Data {
        let sampleRate: UInt32 = 44100
        let channelCount: UInt16 = 1
        let bits: UInt16 = 16
        let byteRate = sampleRate * UInt32(channelCount) * UInt32(bits / 8)
        let blockAlign = channelCount * (bits / 8)
        let dataSize = byteRate * 1
        var d = Data()
        func le<T: FixedWidthInteger>(_ v: T) {
            var x = v.littleEndian
            withUnsafeBytes(of: &x) { d.append(contentsOf: $0) }
        }
        d.append(contentsOf: Array("RIFF".utf8))
        le(UInt32(36 + dataSize))
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8))
        le(UInt32(16))
        le(UInt16(1))
        le(channelCount)
        le(sampleRate)
        le(byteRate)
        le(blockAlign)
        le(bits)
        d.append(contentsOf: Array("data".utf8))
        le(dataSize)
        d.append(contentsOf: [UInt8](repeating: 0, count: Int(dataSize)))
        return d
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let interval: TimeInterval = isBackground ? bgInterval : 1.0
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        tickCount += 1
        let tickNow = Date()
        // 挂起判定阈值要大于当前采样间隔：前台 1s→5s，后台 2s→6s，10s→22s，避免把正常的长间隔误判成挂起
        let expectedInterval = isBackground ? bgInterval : 1.0
        let suspendThreshold = max(5.0, expectedInterval * 2.0 + 2.0)
        if lastTickAt != .distantPast, tickNow.timeIntervalSince(lastTickAt) > suspendThreshold {
            suspendCount += 1
            recordEvent("挂起 \(String(format: "%.1f", tickNow.timeIntervalSince(lastTickAt)))秒")
        }
        lastTickAt = tickNow
        if isBackground {
            bgTicks += 1
            digestTick(tickNow)
            if let due = autoRebuildAt, tickNow >= due {
                attemptAutoRebuild()
            }
        }

        // 保活自愈：音频停止或定位停止时立刻重建
        if keepAlive {
            if !(audioPlayer?.isPlaying ?? false) {
                selfHealAudio("tick 检测到停止")
            }
            if !locationUpdating {
                startLocationKeepAlive()
                selfHealCount += 1
                recordEvent("自愈: 定位重启(tick) #\(selfHealCount)")
            }
        }

        rolloverIfNeeded()

        let wifiNow = readCounters(interface: "en0")
        let cellNow = readCounters(interface: "pdp_ip0")
        let wd = delta(wifiNow.0, lastWifi.0)
        let wu = delta(wifiNow.1, lastWifi.1)
        let cd = delta(cellNow.0, lastCell.0)
        let cu = delta(cellNow.1, lastCell.1)
        lastWifi = wifiNow
        lastCell = cellNow

        todayWiFiDown += wd; todayWiFiUp += wu
        todayCellDown += cd; todayCellUp += cu
        monthWiFiDown += wd; monthWiFiUp += wu
        monthCellDown += cd; monthCellUp += cu

        let now = Date()
        // 优化2：统计在内存里累加，最多每 5 秒落盘一次
        isDirty = true
        if now.timeIntervalSince(lastSaveAt) >= 5.0 {
            saveStats()
        }

        let down: UInt64
        let up: UInt64
        if ifaceName == "Wi-Fi" {
            down = wd; up = wu
        } else if ifaceName == "蜂窝" {
            down = cd; up = cu
        } else {
            down = wd + cd; up = wu + cu
        }

        // 优化3 峰值保持：读到 0 时保留上一个非零速度最多 2 秒，避免看视频时数字乱跳
        if down > 0 {
            lastNonZeroDown = down
            lastNonZeroUp = up
            lastNonZeroAt = now
        }
        let shownDown: UInt64
        let shownUp: UInt64
        if down == 0 && now.timeIntervalSince(lastNonZeroAt) < 2.0 {
            shownDown = lastNonZeroDown
            shownUp = lastNonZeroUp
        } else {
            shownDown = down
            shownUp = up
        }

        // 文本没变就不赋值，避免每秒触发 SwiftUI 整页刷新
        let newDownText = human(Double(shownDown))
        let newUpText = human(Double(shownUp))
        if downText != newDownText { downText = newDownText }
        if upText != newUpText { upText = newUpText }

        let totalD = delta(wifiNow.0, totalStartWifi.0) + delta(cellNow.0, totalStartCell.0)
        let totalU = delta(wifiNow.1, totalStartWifi.1) + delta(cellNow.1, totalStartCell.1)
        // 优化4：读数整数化缩短，最长 4 字符
        let compact = humanCompact(Double(shownDown))
        lastSubmittedCompact = compact
        // 悬浮小窗（画中画保活）同步显示下行网速
        if pipEnabled, let pip = pipController { pip.updateSpeed(compact) }

        // 与上次提交内容完全一致时不调用 update，节省灵动岛后台更新额度
        let state = NetSpeedAttributes.ContentState(
            down: human(Double(shownDown)),
            up: human(Double(shownUp)),
            totalDown: human(Double(totalD)),
            totalUp: human(Double(totalU)),
            iface: ifaceName,
            downCompact: compact
        )
        lastState = state
        let key = stateKey(state)
        let tag = isBackground ? "后" : "前"
        if key == lastSubmittedKey {
            skipUpdateCount += 1
            if isBackground { digestSkips += 1 }
            appendLog("\(tag) 跳过 \(compact)")
            refreshDiagnostics()
            return
        }
        lastSubmittedKey = key

        // 内容有变化就提交一次（后台 tick 本身已是约 2 秒一次），不做时间门槛跳过，避免边界抖动丢更新
        lastActivityUpdate = now
        updateCount += 1
        lastUpdateAt = now
        if isBackground {
            bgSubmitCount += 1
            digestSubmits += 1
        }
        appendLog("\(tag) 提交 \(compact)")
        let submitAt = now
        Task { [weak self] in
            guard let self else { return }
            guard let primary = self.activity else {
                DispatchQueue.main.async { self.appendLog("\(tag) 未提交: 无活动") }
                return
            }
            await primary.update(
                .init(state: state, staleDate: nil, relevanceScore: self.activeRelevanceScore)
            )
            let doneAt = Date()
            let latencyMs = doneAt.timeIntervalSince(submitAt) * 1000
            let isBgAtDone = (tag == "后")
            DispatchQueue.main.async {
                self.appendLog("\(tag) 完成 \(state.downCompact) \(Int(latencyMs))ms")
                self.lastUpdateLatencyMs = latencyMs
                if isBgAtDone {
                    self.digestMaxLatencyMs = max(self.digestMaxLatencyMs, latencyMs)
                }
                // 慢提交：单次 update 耗时 ≥ 3 秒，说明系统在限流/排队，永久记录
                if latencyMs >= self.slowThresholdMs {
                    let elapsedPart: String
                    if let entered = self.bgEnteredAt {
                        elapsedPart = String(format: "后台+%.0fs", doneAt.timeIntervalSince(entered))
                    } else {
                        elapsedPart = "前台"
                    }
                    let lp = ProcessInfo.processInfo.isLowPowerModeEnabled ? "低电量=开" : "低电量=关"
                    let aid = String(primary.id.prefix(4))
                    self.appendSlow("\(self.clock(doneAt)) \(tag) \(String(format: "%.1f", latencyMs / 1000))s \(elapsedPart) \(lp) 活动=\(aid)")
                }
                if isBgAtDone {
                    self.bgDoneCount += 1
                    if let last = self.lastBgDoneAt {
                        self.maxBgDoneGap = max(self.maxBgDoneGap, doneAt.timeIntervalSince(last))
                    }
                    self.lastBgDoneAt = doneAt
                } else {
                    self.lastBgDoneAt = nil
                }
            }
        }
        refreshDiagnostics()
    }

    // MARK: - 灵动岛「刷新」按钮（App Intents 在后台唤醒进程执行）

    /// 现场做一次约 1 秒的双点采样并立刻更新实时活动。
    /// 不经过定时 tick、不动 lastWifi/lastCell 与今日/本月统计，避免重复计入流量。
    @MainActor
    func refreshFromButton() async {
        let existing = Activity<NetSpeedAttributes>.activities
        guard activity != nil || !existing.isEmpty else {
            recordEvent("刷新按钮: 当前无活动")
            refreshDiagnostics()
            return
        }
        manualRefreshCount += 1
        let tag = isBackground ? "后" : "前"
        recordEvent("灵动岛刷新按钮 #\(manualRefreshCount)")
        appendLog("\(tag) 手动刷新 开始")

        let w0 = readCounters(interface: "en0")
        let c0 = readCounters(interface: "pdp_ip0")
        let t0 = Date()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let w1 = readCounters(interface: "en0")
        let c1 = readCounters(interface: "pdp_ip0")
        let dt = max(Date().timeIntervalSince(t0), 0.1)

        let wd = Double(delta(w1.0, w0.0)) / dt
        let wu = Double(delta(w1.1, w0.1)) / dt
        let cd = Double(delta(c1.0, c0.0)) / dt
        let cu = Double(delta(c1.1, c0.1)) / dt
        let down: Double
        let up: Double
        if ifaceName == "Wi-Fi" {
            down = wd; up = wu
        } else if ifaceName == "蜂窝" {
            down = cd; up = cu
        } else {
            down = wd + cd; up = wu + cu
        }

        let totalD: UInt64
        let totalU: UInt64
        if isRunning && statsReady {
            totalD = delta(w1.0, totalStartWifi.0) + delta(c1.0, totalStartCell.0)
            totalU = delta(w1.1, totalStartWifi.1) + delta(c1.1, totalStartCell.1)
        } else {
            totalD = 0
            totalU = 0
        }
        let compact = humanCompact(down)
        let state = NetSpeedAttributes.ContentState(
            down: human(down),
            up: human(up),
            totalDown: totalD == 0 ? "0 B" : human(Double(totalD)),
            totalUp: totalU == 0 ? "0 B" : human(Double(totalU)),
            iface: ifaceName,
            downCompact: compact
        )
        // 首选：重建活动（LiveActivityIntent 允许在后台 Activity.request），重置灵动岛的刷新窗口
        if isRunning {
            lastState = state
            let before = recreateCount
            recreateActivity()
            if recreateCount > before {
                manualRebuildOK += 1
                lastSubmittedCompact = compact
                lastUpdateAt = Date()
                let aid = activity.map { String($0.id.prefix(4)) } ?? "-"
                appendLog("\(tag) 手动刷新 重建成功 主=\(aid)")
                refreshDiagnostics()
                return
            }
            manualRebuildFail += 1
            appendLog("\(tag) 手动刷新 重建失败，回退更新")
        } else {
            // 进程被按钮冷启动唤醒、没有监控状态：直接新建一张最新活动，成功后再结束旧活动
            do {
                let fresh = try Activity.request(
                    attributes: NetSpeedAttributes(),
                    content: .init(state: state, staleDate: nil, relevanceScore: activeRelevanceScore),
                    pushType: nil
                )
                activity = fresh
                lastState = state
                lastSubmittedKey = stateKey(state)
                lastSubmittedCompact = compact
                lastUpdateAt = Date()
                manualRebuildOK += 1
                recordEvent("按钮重建 成功 活动=\(String(fresh.id.prefix(4)))")
                appendLog("\(tag) 手动刷新 重建成功 主=\(String(fresh.id.prefix(4)))")
                for old in existing { await old.end(nil, dismissalPolicy: .immediate) }
                refreshDiagnostics()
                return
            } catch {
                manualRebuildFail += 1
                recordEvent("按钮重建失败: \(error.localizedDescription)")
                appendLog("\(tag) 手动刷新 重建失败，回退更新")
            }
        }

        // 回退：只更新内容（不能解除降频，只能让数字跳一次）
        lastState = state
        lastSubmittedKey = stateKey(state)
        lastSubmittedCompact = compact
        lastUpdateAt = Date()
        updateCount += 1

        // 目标活动：优先本次监控跟踪的活动；进程被按钮冷启动唤醒时没有跟踪对象，就更新现存活动
        let targets: [Activity<NetSpeedAttributes>] = activity.map { [$0] } ?? existing
        let submitAt = Date()
        for act in targets {
            await act.update(.init(state: state, staleDate: nil, relevanceScore: activeRelevanceScore))
        }
        let doneAt = Date()
        let latencyMs = doneAt.timeIntervalSince(submitAt) * 1000
        lastUpdateLatencyMs = latencyMs
        if latencyMs >= slowThresholdMs {
            let elapsedPart: String
            if let entered = bgEnteredAt {
                elapsedPart = String(format: "后台+%.0fs", doneAt.timeIntervalSince(entered))
            } else {
                elapsedPart = "前台"
            }
            let lp = ProcessInfo.processInfo.isLowPowerModeEnabled ? "低电量=开" : "低电量=关"
            appendSlow("\(clock(doneAt)) 手动 \(String(format: "%.1f", latencyMs / 1000))s \(elapsedPart) \(lp)")
        }
        appendLog("\(tag) 手动刷新 完成 \(compact) \(Int(latencyMs))ms")
        refreshDiagnostics()
    }

    func refreshDiagnostics(force: Bool = false) {
        let now = Date()
        pruneLog(now)
        // 面板收起时不构建文本：避免 diagnosticText 每秒变化导致整个主界面重绘
        guard diagnosticsVisible || force else { return }
        let age: String
        if lastUpdateAt == .distantPast {
            age = "从未"
        } else {
            age = String(format: "%.1f 秒前", now.timeIntervalSince(lastUpdateAt))
        }
        let appState: String
        switch UIApplication.shared.applicationState {
        case .active: appState = "前台"
        case .inactive: appState = "不活跃"
        case .background: appState = "后台"
        @unknown default: appState = "未知"
        }
        let intervalText = String(format: "%.1f", isBackground ? bgInterval : 1.0)
        let bgInfo: String
        if let entered = bgEnteredAt {
            bgInfo = "后台累计 tick=\(bgTicks)  本次后台=\(String(format: "%.1f", max(0, now.timeIntervalSince(entered)))) 秒"
        } else {
            bgInfo = "后台累计 tick=\(bgTicks)  上次后台=\(String(format: "%.1f", lastBgSeconds)) 秒"
        }
        let authText: String
        switch locationManager.authorizationStatus {
        case .authorizedAlways: authText = "始终允许"
        case .authorizedWhenInUse: authText = "使用期间"
        case .denied: authText = "已拒绝"
        case .restricted: authText = "受限"
        case .notDetermined: authText = "未决定"
        @unknown default: authText = "未知"
        }
        let latencyText = lastUpdateLatencyMs < 0 ? "无" : String(format: "%.0fms", lastUpdateLatencyMs)
        let gapText = String(format: "%.1f 秒", maxBgDoneGap)
        let slowText = slowEntries.isEmpty ? "（无）" : slowEntries.reversed().joined(separator: "\n")
        let digestText = digestEntries.isEmpty ? "（无）" : digestEntries.reversed().map { $0.text }.joined(separator: "\n")
        let detailTotal = logEntries.count
        let detailShown = min(detailTotal, detailDisplayCount)
        let logText = logEntries.suffix(detailDisplayCount).reversed().map { $0.text }.joined(separator: "\n")
        pruneEvents(now)
        let eventText = eventEntries.isEmpty ? "（无）" : eventEntries.reversed().map { $0.text }.joined(separator: "\n")
        let aid = activity.map { String($0.id.prefix(4)) } ?? "-"
        diagnosticText = """
        tick=\(tickCount)  update=\(updateCount)  上次更新=\(age)
        最后提交 downCompact=\(lastSubmittedCompact)  采样间隔=\(intervalText)s
        状态=\(appState)  低电量=\(ProcessInfo.processInfo.isLowPowerModeEnabled ? "开" : "关")
        活动数=\(Activity<NetSpeedAttributes>.activities.count)  当前活动=\(aid)
        保活开关=\(keepAlive)  音频: active=\(audioPlayer?.isPlaying ?? false)
        画中画保活=\(pipEnabled ? "开" : "关") 支持=\(VideoCallPiPKeepAliveController.isSupported) 可开启=\(pipPossible) 进行中=\(pipActive) 私有=\(pipPrivateNote)\(pipLastError.isEmpty ? "" : " 错误=\(pipLastError)")
        定位: 授权=\(authText) upd=\(locationUpdating) 次数=\(locationUpdatesCount) 后台定位=\(locationManager.allowsBackgroundLocationUpdates)
        \(bgInfo)
        后台提交=\(bgSubmitCount) 后台完成=\(bgDoneCount) 延迟=\(latencyText) 后台最大完成间隔=\(gapText)
        额度节省: 跳过更新=\(skipUpdateCount) 重建活动=\(recreateCount) 清理遗留=\(orphanCleanupCount) 手动刷新=\(manualRefreshCount) 按钮重建=成功\(manualRebuildOK)/失败\(manualRebuildFail) 自动重建=成功\(autoRebuildCount)/失败\(autoRebuildFailCount)
        挂起次数=\(suspendCount) 自愈次数=\(selfHealCount)
        ——— 关键事件（保留2小时，新→旧）———
        \(eventText)
        ——— 慢提交记录（单次≥3秒，新→旧）———
        \(slowText)
        ——— 后台摘要（每30秒一条，新→旧，保留2小时）———
        \(digestText)
        ——— 最近5分钟明细（新→旧，显示 \(detailShown)/\(detailTotal) 条）———
        \(logText)
        """
    }

    private func readCounters(interface: String?) -> (UInt64, UInt64) {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0 else { return (0, 0) }
        defer { freeifaddrs(addrs) }
        var cursor = addrs
        var ib: UInt64 = 0
        var ob: UInt64 = 0
        while let pointer = cursor {
            let name = String(cString: pointer.pointee.ifa_name)
            if interface == nil || name == interface,
               let data = pointer.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                ib += UInt64(data.pointee.ifi_ibytes)
                ob += UInt64(data.pointee.ifi_obytes)
            }
            cursor = pointer.pointee.ifa_next
        }
        return (ib, ob)
    }

    private func delta(_ now: UInt64, _ last: UInt64) -> UInt64 {
        now >= last ? now - last : 0
    }

    private func human(_ bytes: Double) -> String {
        if bytes < 1024 { return "\(Int(bytes)) B/s" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB/s", bytes / 1024) }
        return String(format: "%.1f MB/s", bytes / 1024 / 1024)
    }

    private func humanCompact(_ bytes: Double) -> String {
        if bytes < 1024 { return "\(Int(bytes))" }
        if bytes < 1024 * 1024 { return String(format: "%.0fK", bytes / 1024) }
        return String(format: "%.1fM", bytes / 1024 / 1024)
    }

    // MARK: - 统计持久化

    private func key(_ name: String) -> String { "ns.stats.\(name)" }

    private func readU64(_ d: UserDefaults, _ k: String) -> UInt64 {
        UInt64(d.string(forKey: key(k)) ?? "0") ?? 0
    }

    private func writeU64(_ d: UserDefaults, _ k: String, _ v: UInt64) {
        d.set(String(v), forKey: key(k))
    }

    // 日期 formatter 复用，避免每个 tick 都新建（DateFormatter 初始化较贵）
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private static let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM"
        return f
    }()

    private func dateKey(_ component: Calendar.Component, for date: Date = Date()) -> String {
        component == .day
            ? Self.dayFormatter.string(from: date)
            : Self.monthFormatter.string(from: date)
    }

    private var currentTotals: TrafficTotals {
        TrafficTotals(wDown: todayWiFiDown, wUp: todayWiFiUp, cDown: todayCellDown, cUp: todayCellUp)
    }
    private var currentMonthTotals: TrafficTotals {
        TrafficTotals(wDown: monthWiFiDown, wUp: monthWiFiUp, cDown: monthCellDown, cUp: monthCellUp)
    }

    // 历史字典读写（JSON 编码到 UserDefaults）
    private func loadHistory() {
        let d = UserDefaults.standard
        let dec = JSONDecoder()
        if let data = d.data(forKey: key("dailyHistory")),
           let obj = try? dec.decode([String: TrafficTotals].self, from: data) {
            dailyHistory = obj
        }
        if let data = d.data(forKey: key("monthlyHistory")),
           let obj = try? dec.decode([String: TrafficTotals].self, from: data) {
            monthlyHistory = obj
        }
    }

    private func persistHistory() {
        let d = UserDefaults.standard
        let enc = JSONEncoder()
        if let data = try? enc.encode(dailyHistory) { d.set(data, forKey: key("dailyHistory")) }
        if let data = try? enc.encode(monthlyHistory) { d.set(data, forKey: key("monthlyHistory")) }
    }

    private func pruneDailyHistory() {
        guard dailyHistory.count > dailyHistoryLimit else { return }
        let keep = Set(dailyHistory.keys.sorted(by: >).prefix(dailyHistoryLimit))
        dailyHistory = dailyHistory.filter { keep.contains($0.key) }
    }

    private func pruneMonthlyHistory() {
        guard monthlyHistory.count > monthlyHistoryLimit else { return }
        let keep = Set(monthlyHistory.keys.sorted(by: >).prefix(monthlyHistoryLimit))
        monthlyHistory = monthlyHistory.filter { keep.contains($0.key) }
    }

    private func resetToday() {
        todayWiFiDown = 0; todayWiFiUp = 0; todayCellDown = 0; todayCellUp = 0
    }

    private func resetMonth() {
        monthWiFiDown = 0; monthWiFiUp = 0; monthCellDown = 0; monthCellUp = 0
    }

    private func loadStats() {
        let d = UserDefaults.standard
        let today = dateKey(.day)
        let month = dateKey(.month)
        loadHistory()

        let storedDay = d.string(forKey: key("day"))
        if storedDay == today {
            todayWiFiDown = readU64(d, "twd"); todayWiFiUp = readU64(d, "twu")
            todayCellDown = readU64(d, "tcd"); todayCellUp = readU64(d, "tcu")
        } else {
            // 上次落盘属于更早的一天：先归档到对应日期，再清零今天（同时把落盘值写 0，避免中途被杀导致明天重复计入）
            if let old = storedDay, dailyHistory[old] == nil {
                let archived = TrafficTotals(wDown: readU64(d, "twd"), wUp: readU64(d, "twu"),
                                             cDown: readU64(d, "tcd"), cUp: readU64(d, "tcu"))
                if archived.total > 0 { dailyHistory[old] = archived }
            }
            resetToday()
            d.set(today, forKey: key("day"))
            writeU64(d, "twd", 0); writeU64(d, "twu", 0)
            writeU64(d, "tcd", 0); writeU64(d, "tcu", 0)
        }

        let storedMonth = d.string(forKey: key("month"))
        if storedMonth == month {
            monthWiFiDown = readU64(d, "mwd"); monthWiFiUp = readU64(d, "mwu")
            monthCellDown = readU64(d, "mcd"); monthCellUp = readU64(d, "mcu")
        } else {
            if let old = storedMonth, monthlyHistory[old] == nil {
                let archived = TrafficTotals(wDown: readU64(d, "mwd"), wUp: readU64(d, "mwu"),
                                             cDown: readU64(d, "mcd"), cUp: readU64(d, "mcu"))
                if archived.total > 0 { monthlyHistory[old] = archived }
            }
            resetMonth()
            d.set(month, forKey: key("month"))
            writeU64(d, "mwd", 0); writeU64(d, "mwu", 0)
            writeU64(d, "mcd", 0); writeU64(d, "mcu", 0)
        }

        // 当天/当月实时值覆盖历史同名条目（旧版本升级时也借此回填历史）
        dailyHistory[today] = currentTotals
        monthlyHistory[month] = currentMonthTotals
        pruneDailyHistory()
        pruneMonthlyHistory()
        persistHistory()

        statsReady = d.object(forKey: key("lwd")) != nil
        if statsReady {
            lastWifi = (readU64(d, "lwd"), readU64(d, "lwu"))
            lastCell = (readU64(d, "lcd"), readU64(d, "lcu"))
        }
    }

    private func saveStats() {
        let d = UserDefaults.standard
        let today = dateKey(.day)
        let month = dateKey(.month)
        writeU64(d, "twd", todayWiFiDown); writeU64(d, "twu", todayWiFiUp)
        writeU64(d, "tcd", todayCellDown); writeU64(d, "tcu", todayCellUp)
        writeU64(d, "mwd", monthWiFiDown); writeU64(d, "mwu", monthWiFiUp)
        writeU64(d, "mcd", monthCellDown); writeU64(d, "mcu", monthCellUp)
        writeU64(d, "lwd", lastWifi.0); writeU64(d, "lwu", lastWifi.1)
        writeU64(d, "lcd", lastCell.0); writeU64(d, "lcu", lastCell.1)
        d.set(today, forKey: key("day"))
        d.set(month, forKey: key("month"))

        // 同步当天/当月到历史，再落盘
        dailyHistory[today] = currentTotals
        monthlyHistory[month] = currentMonthTotals
        pruneDailyHistory()
        pruneMonthlyHistory()
        persistHistory()

        lastSaveAt = Date()
        isDirty = false
    }

    private func rolloverIfNeeded() {
        let d = UserDefaults.standard
        var changed = false
        let today = dateKey(.day)
        let storedDay = d.string(forKey: key("day"))
        if storedDay != today {
            // 跨天：把昨天的累计归档到它自己的日期，再清零今天（落盘值同步写 0，防止中途被杀后重复计入）
            if let old = storedDay, dailyHistory[old] != currentTotals {
                dailyHistory[old] = currentTotals
            }
            resetToday()
            d.set(today, forKey: key("day"))
            writeU64(d, "twd", 0); writeU64(d, "twu", 0)
            writeU64(d, "tcd", 0); writeU64(d, "tcu", 0)
            dailyHistory[today] = TrafficTotals()
            changed = true
        }
        let month = dateKey(.month)
        let storedMonth = d.string(forKey: key("month"))
        if storedMonth != month {
            if let old = storedMonth, monthlyHistory[old] != currentMonthTotals {
                monthlyHistory[old] = currentMonthTotals
            }
            resetMonth()
            d.set(month, forKey: key("month"))
            writeU64(d, "mwd", 0); writeU64(d, "mwu", 0)
            writeU64(d, "mcd", 0); writeU64(d, "mcu", 0)
            monthlyHistory[month] = TrafficTotals()
            changed = true
        }
        if changed {
            pruneDailyHistory()
            pruneMonthlyHistory()
            persistHistory()
        }
    }

    // MARK: - 主页统计查询

    /// 本月已过天数（用于日均）
    var monthDayCount: Int {
        max(1, Calendar.current.component(.day, from: Date()))
    }

    /// 近 N 天（含今天，旧→新）：今天用实时累加值，其余取每日历史
    func recentDays(_ n: Int) -> [DayUsage] {
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: Date())
        let todayKey = dateKey(.day)
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        var out: [DayUsage] = []
        for offset in stride(from: n - 1, through: 0, by: -1) {
            guard let date = cal.date(byAdding: .day, value: -offset, to: startOfToday) else { continue }
            let k = dateKey(.day, for: date)
            let isToday = k == todayKey
            let totals = isToday ? currentTotals : (dailyHistory[k] ?? TrafficTotals())
            let label = isToday ? "今天" : names[(cal.component(.weekday, from: date) - 1) % 7]
            out.append(DayUsage(key: k, date: date, label: label, totals: totals, isToday: isToday))
        }
        return out
    }

    /// 历史月份（新→旧）：当月用实时累加值，其余取每月历史；过滤全 0 的旧月份
    var monthlyUsage: [MonthUsage] {
        let currentKey = dateKey(.month)
        var map = monthlyHistory
        map[currentKey] = currentMonthTotals
        return map.keys.sorted(by: >).compactMap { k in
            guard let t = map[k] else { return nil }
            let isCurrent = k == currentKey
            if !isCurrent && t.total == 0 { return nil }
            return MonthUsage(key: k, label: Self.monthLabel(k), totals: t, isCurrent: isCurrent)
        }
    }

    private static func monthLabel(_ key: String) -> String {
        let parts = key.split(separator: "-")
        guard parts.count == 2, let m = Int(parts[1]) else { return key }
        return "\(parts[0])年\(m)月"
    }
}
