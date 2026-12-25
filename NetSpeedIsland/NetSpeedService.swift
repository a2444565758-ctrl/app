import ActivityKit
import AVFoundation
import Combine
import Foundation
import Network
import SwiftUI
import UIKit

final class NetSpeedService: NSObject, ObservableObject {
    @Published var downText: String = "0 B/s"
    @Published var upText: String = "0 B/s"
    @Published var ifaceName: String = "—"
    @Published var isRunning: Bool = false
    @Published var keepAlive: Bool = false
    @Published var statusMessage: String = "尚未启动"
    @Published var pipStatus: String = "未开启"
    @Published var diagnosticText: String = "尚未开始"

    private var pipSourceView: UIView?
    private var tickCount: Int = 0
    private var updateCount: Int = 0
    private var lastUpdateAt: Date = .distantPast
    private var lastSubmittedCompact: String = ""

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
        if savedKeepAlive {
            startSilentAudio()
        }

        PiPKeepAliveManager.shared.$status
            .receive(on: DispatchQueue.main)
            .assign(to: &$pipStatus)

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
            stopSilentAudio()
            startSilentAudio()
        @unknown default:
            break
        }
    }

    @objc private func appDidEnterBackground() {
        isBackground = true
        if isRunning { scheduleTimer() }
        if isDirty { saveStats() }
        refreshDiagnostics()
    }

    @objc private func appDidBecomeActive() {
        isBackground = false
        if isRunning { scheduleTimer() }
        refreshDiagnostics()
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
        do {
            activity = try Activity.request(
                attributes: NetSpeedAttributes(),
                content: .init(state: state, staleDate: nil),
                pushType: nil
            )
        } catch {
            statusMessage = "启动实时活动失败：\(error.localizedDescription)"
            return
        }
        lastActivityUpdate = Date()
        isRunning = true
        statusMessage = keepAlive
            ? "已启动，0.1pt 隐藏小窗 + 静音保活已开启：切到后台灵动岛仍会更新。"
            : "已启动，但后台保活未开启：切到后台后灵动岛会停更，可在上方打开开关。"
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
        isRunning = false
        stopPiP()
        statusMessage = "已停止"
    }

    func setPiPSourceView(_ view: UIView) {
        pipSourceView = view
    }

    /// 必须在「开始监控」按钮的同步调用栈中调用，iOS 才允许拉起 PiP
    func startPiP() {
        guard keepAlive else { return }
        PiPKeepAliveManager.shared.start(from: pipSourceView)
    }

    func stopPiP() {
        PiPKeepAliveManager.shared.stop()
    }

    func setKeepAlive(_ enabled: Bool) {
        keepAlive = enabled
        UserDefaults.standard.set(enabled, forKey: "ns.keepAlive")
        if enabled {
            if startSilentAudio() {
                statusMessage = "后台保活已开启：静音音频循环，较省电，统计也更完整。"
            }
            if isRunning { startPiP() }
        } else {
            stopPiP()
            stopSilentAudio()
            statusMessage = "后台保活已关闭。切到后台后更新与统计会暂停。"
        }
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
        let interval: TimeInterval = isBackground ? 2.0 : 1.0
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        tickCount += 1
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

        downText = human(Double(shownDown))
        upText = human(Double(shownUp))

        let totalD = delta(wifiNow.0, totalStartWifi.0) + delta(cellNow.0, totalStartCell.0)
        let totalU = delta(wifiNow.1, totalStartWifi.1) + delta(cellNow.1, totalStartCell.1)
        // 优化4：读数整数化缩短，最长 4 字符
        let compact = humanCompact(Double(shownDown))
        lastSubmittedCompact = compact

        // 前台每次 tick 都提交，后台按 2 秒保底，避免节流导致灵动岛看起来不跳
        if !isBackground || now.timeIntervalSince(lastActivityUpdate) >= 2.0 {
            lastActivityUpdate = now
            updateCount += 1
            lastUpdateAt = now
            let state = NetSpeedAttributes.ContentState(
                down: human(Double(shownDown)),
                up: human(Double(shownUp)),
                totalDown: human(Double(totalD)),
                totalUp: human(Double(totalU)),
                iface: ifaceName,
                downCompact: compact
            )
            Task { [weak self] in
                guard let self, let activity = self.activity else { return }
                await activity.update(
                    .init(state: state, staleDate: Date().addingTimeInterval(10))
                )
            }
        }
        refreshDiagnostics()
    }

    func refreshDiagnostics() {
        let age: String
        if lastUpdateAt == .distantPast {
            age = "从未"
        } else {
            age = String(format: "%.1f 秒前", Date().timeIntervalSince(lastUpdateAt))
        }
        let appState: String
        switch UIApplication.shared.applicationState {
        case .active: appState = "前台"
        case .inactive: appState = "不活跃"
        case .background: appState = "后台"
        @unknown default: appState = "未知"
        }
        let session = AVAudioSession.sharedInstance()
        let intervalText = isBackground ? "2.0" : "1.0"
        diagnosticText = """
        tick=\(tickCount)  update=\(updateCount)  上次更新=\(age)
        最后提交 downCompact=\(lastSubmittedCompact)  采样间隔=\(intervalText)s
        状态=\(appState)  低电量=\(ProcessInfo.processInfo.isLowPowerModeEnabled ? "开" : "关")
        保活开关=\(keepAlive)  音频: category=\(session.category.rawValue) active=\(audioPlayer?.isPlaying ?? false)
        \(PiPKeepAliveManager.shared.makeDiagnostic())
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
        return String(format: "%.0fM", bytes / 1024 / 1024)
    }

    // MARK: - 统计持久化

    private func key(_ name: String) -> String { "ns.stats.\(name)" }

    private func readU64(_ d: UserDefaults, _ k: String) -> UInt64 {
        UInt64(d.string(forKey: key(k)) ?? "0") ?? 0
    }

    private func writeU64(_ d: UserDefaults, _ k: String, _ v: UInt64) {
        d.set(String(v), forKey: key(k))
    }

    private func dateKey(_ component: Calendar.Component) -> String {
        let f = DateFormatter()
        f.dateFormat = (component == .day) ? "yyyy-MM-dd" : "yyyy-MM"
        return f.string(from: Date())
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
        if d.string(forKey: key("day")) == today {
            todayWiFiDown = readU64(d, "twd"); todayWiFiUp = readU64(d, "twu")
            todayCellDown = readU64(d, "tcd"); todayCellUp = readU64(d, "tcu")
        } else {
            d.set(today, forKey: key("day"))
            resetToday()
        }
        if d.string(forKey: key("month")) == month {
            monthWiFiDown = readU64(d, "mwd"); monthWiFiUp = readU64(d, "mwu")
            monthCellDown = readU64(d, "mcd"); monthCellUp = readU64(d, "mcu")
        } else {
            d.set(month, forKey: key("month"))
            resetMonth()
        }
        statsReady = d.object(forKey: key("lwd")) != nil
        if statsReady {
            lastWifi = (readU64(d, "lwd"), readU64(d, "lwu"))
            lastCell = (readU64(d, "lcd"), readU64(d, "lcu"))
        }
    }

    private func saveStats() {
        let d = UserDefaults.standard
        writeU64(d, "twd", todayWiFiDown); writeU64(d, "twu", todayWiFiUp)
        writeU64(d, "tcd", todayCellDown); writeU64(d, "tcu", todayCellUp)
        writeU64(d, "mwd", monthWiFiDown); writeU64(d, "mwu", monthWiFiUp)
        writeU64(d, "mcd", monthCellDown); writeU64(d, "mcu", monthCellUp)
        writeU64(d, "lwd", lastWifi.0); writeU64(d, "lwu", lastWifi.1)
        writeU64(d, "lcd", lastCell.0); writeU64(d, "lcu", lastCell.1)
        d.set(dateKey(.day), forKey: key("day"))
        d.set(dateKey(.month), forKey: key("month"))
        lastSaveAt = Date()
        isDirty = false
    }

    private func rolloverIfNeeded() {
        let d = UserDefaults.standard
        let today = dateKey(.day)
        if d.string(forKey: key("day")) != today {
            resetToday()
            d.set(today, forKey: key("day"))
        }
        let month = dateKey(.month)
        if d.string(forKey: key("month")) != month {
            resetMonth()
            d.set(month, forKey: key("month"))
        }
    }
}
