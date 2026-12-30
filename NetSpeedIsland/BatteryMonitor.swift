import Foundation
import UIKit

/// 一次电池读数（只用公开 API：电量百分比、充电状态、低电量模式）
struct BatterySnapshot: Equatable {
    var levelPercent: Int?
    var chargeStateText: String = "未知"
    var isCharging: Bool = false
    var lowPowerMode: Bool = false
}

/// 电池信息读取：不常驻定时器，界面出现 / 回到前台 / 点刷新时才读一次
final class BatteryMonitor: ObservableObject {
    @Published private(set) var snapshot = BatterySnapshot()

    func refresh() {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        var snap = BatterySnapshot()
        let level = device.batteryLevel
        snap.levelPercent = level >= 0 ? Int((level * 100).rounded()) : nil
        switch device.batteryState {
        case .charging:
            snap.chargeStateText = "正在充电"
            snap.isCharging = true
        case .full:
            snap.chargeStateText = "已充满"
            snap.isCharging = true
        case .unplugged:
            snap.chargeStateText = "未充电"
        default:
            snap.chargeStateText = "未知"
        }
        snap.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        snapshot = snap
    }
}
