import ActivityKit
import Combine
import CoreLocation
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

    // 灵动岛更新节流：有变化才重绘，保底 2 秒一次
    private var lastCompact: String = ""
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
    private let locationManager = CLLocationManager()

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = 300.0
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.pausesLocationUpdatesAutomatically = false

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
    }

    @objc private func appDidEnterBackground() {
        isBackground = true
        if isRunning { scheduleTimer() }
        if isDirty { saveStats() }
    }

    @objc private func appDidBecomeActive() {
        isBackground = false
        if isRunning { scheduleTimer() }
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
        lastCompact = "0"
        lastActivityUpdate = Date()
        isRunning = true
        statusMessage = "已启动。统计在本机累计；精确统计需开「后台保活」，但会增加耗电。"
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
        statusMessage = "已停止"
    }

    func setKeepAlive(_ enabled: Bool) {
        keepAlive = enabled
        if enabled {
            locationManager.requestAlwaysAuthorization()
            locationManager.startUpdatingLocation()
            statusMessage = "后台保活已开启：会持续使用定位权限，耗电明显增加，统计也更完整。"
        } else {
            locationManager.stopUpdatingLocation()
            statusMessage = "后台保活已关闭。切到后台后更新与统计会暂停。"
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let interval: TimeInterval = isBackground ? 2.0 : 1.0
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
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

        if compact != lastCompact || now.timeIntervalSince(lastActivityUpdate) >= 2.0 {
            lastCompact = compact
            lastActivityUpdate = now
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
                do {
                    try await activity.update(
                        .init(state: state, staleDate: Date().addingTimeInterval(3))
                    )
                } catch {
                    await MainActor.run {
                        self.statusMessage = "更新失败：\(error.localizedDescription)"
                    }
                }
            }
        }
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

extension NetSpeedService: CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedAlways:
            if keepAlive { manager.startUpdatingLocation() }
        case .denied, .restricted:
            DispatchQueue.main.async {
                self.statusMessage = "定位权限被拒绝，后台保活不可用"
            }
        default:
            break
        }
    }
}
