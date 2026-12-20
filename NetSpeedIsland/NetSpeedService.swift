import ActivityKit
import Combine
import CoreLocation
import Foundation
import Network
import SwiftUI

final class NetSpeedService: NSObject, ObservableObject {
    @Published var downText: String = "0 B/s"
    @Published var upText: String = "0 B/s"
    @Published var ifaceName: String = "—"
    @Published var isRunning: Bool = false
    @Published var keepAlive: Bool = false
    @Published var statusMessage: String = "尚未启动"

    private var activity: Activity<NetSpeedAttributes>?
    private var timer: Timer?
    private var lastBytes: (UInt64, UInt64) = (0, 0)
    private var totalStart: (UInt64, UInt64) = (0, 0)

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
    }

    func start() {
        guard !isRunning else { return }

        let name = currentInterfaceName()
        let now = readCounters(interface: name)
        lastBytes = now
        totalStart = now

        let state = NetSpeedAttributes.ContentState(
            down: "0 B/s",
            up: "0 B/s",
            totalDown: "0 B",
            totalUp: "0 B",
            iface: ifaceName,
            downCompact: "0"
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

        isRunning = true
        statusMessage = "已启动。App 在前台时每秒刷新；切到后台后如需继续刷新，请打开「后台保活」。"
        scheduleTimer()
    }

    func stop() {
        timer?.invalidate()
        timer = nil

        let current = activity
        Task {
            await current?.end(nil, dismissalPolicy: .immediate)
        }

        activity = nil
        isRunning = false
        statusMessage = "已停止"
    }

    func setKeepAlive(_ enabled: Bool) {
        keepAlive = enabled
        if enabled {
            locationManager.requestAlwaysAuthorization()
            locationManager.startUpdatingLocation()
            statusMessage = "后台保活已开启：会持续使用定位权限，耗电明显增加。"
        } else {
            locationManager.stopUpdatingLocation()
            statusMessage = "后台保活已关闭。切到后台后更新会暂停。"
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        let name = currentInterfaceName()
        let now = readCounters(interface: name)

        let dDown = now.0 >= lastBytes.0 ? now.0 - lastBytes.0 : 0
        let dUp = now.1 >= lastBytes.1 ? now.1 - lastBytes.1 : 0
        lastBytes = now

        let down = human(Double(dDown))
        let up = human(Double(dUp))
        downText = down
        upText = up

        let totalD = human(Double(now.0 >= totalStart.0 ? now.0 - totalStart.0 : 0))
        let totalU = human(Double(now.1 >= totalStart.1 ? now.1 - totalStart.1 : 0))

        let state = NetSpeedAttributes.ContentState(
            down: down,
            up: up,
            totalDown: totalD,
            totalUp: totalU,
            iface: ifaceName,
            downCompact: humanCompact(Double(dDown))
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

    private func currentInterfaceName() -> String? {
        if ifaceName == "Wi-Fi" { return "en0" }
        if ifaceName == "蜂窝" { return "pdp_ip0" }
        return nil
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

    private func human(_ bytes: Double) -> String {
        if bytes < 1024 {
            return "\(Int(bytes)) B/s"
        }
        if bytes < 1024 * 1024 {
            return String(format: "%.1f KB/s", bytes / 1024)
        }
        return String(format: "%.1f MB/s", bytes / 1024 / 1024)
    }

    private func humanCompact(_ bytes: Double) -> String {
        if bytes < 1024 {
            return "\(Int(bytes))"
        }
        if bytes < 1024 * 1024 {
            return String(format: "%.0fK", bytes / 1024)
        }
        return String(format: "%.1fM", bytes / 1024 / 1024)
    }
}

extension NetSpeedService: CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedAlways:
            if keepAlive {
                manager.startUpdatingLocation()
            }
        case .denied, .restricted:
            DispatchQueue.main.async {
                self.statusMessage = "定位权限被拒绝，后台保活不可用"
            }
        default:
            break
        }
    }
}
