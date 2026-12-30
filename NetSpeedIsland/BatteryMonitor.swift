import Foundation
import UIKit

/// 一次电池读数（mAh / mV / mA / °C），读不到的字段为 nil
struct BatterySnapshot: Equatable {
    var currentCapacity: Int?      // 当前电池容量 mAh
    var designCapacity: Int?       // 设计最大容量 mAh
    var maxCapacity: Int?          // 有效最大容量 mAh
    var cycleCount: Int?           // 充电周期
    var voltageMv: Int?            // 电压 mV
    var amperageMa: Int?           // 电流 mA（充电为正，放电为负）
    var temperatureC: Double?      // 电池温度 °C
    var isCharging: Bool = false
    var errorText: String?
    var debugText: String?

    /// 有效最大相对设计最大的偏差百分比，例如 +7.4
    var healthDeltaPercent: Double? {
        guard let design = designCapacity, design > 0, let maxCap = maxCapacity else { return nil }
        return (Double(maxCap) / Double(design) - 1) * 100
    }

    /// 当前充电功率（W）= 电压 × 电流；未充电且电流很小时记 0
    var chargingWatts: Double? {
        guard let v = voltageMv, let a = amperageMa else { return nil }
        let power = Double(v) * Double(abs(a)) / 1_000_000
        if isCharging { return power }
        return a > 40 ? power : 0
    }
}

/// 电池信息读取：不常驻定时器，界面出现 / 回到前台 / 点刷新时才读一次
final class BatteryMonitor: ObservableObject {
    @Published private(set) var snapshot = BatterySnapshot()

    // 用裸指针而不是 Unmanaged/CF 对象传这些参数：matching 字典的 +1 引用由 IOServiceGetMatchingService 接管并释放，
    // 如果交给 Swift ARC 管理会被重复释放导致闪退（EXC_BAD_ACCESS）
    private typealias MatchingFn = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutableRawPointer?
    private typealias GetServiceFn = @convention(c) (UInt32, UnsafeMutableRawPointer?) -> UInt32
    private typealias CreatePropsFn = @convention(c) (UInt32, UnsafeMutablePointer<UnsafeMutableRawPointer?>?, UnsafeRawPointer?, UInt32) -> Int32
    private typealias ReleaseFn = @convention(c) (UInt32) -> Int32

    private struct IOKit {
        let matching: MatchingFn
        let getService: GetServiceFn
        let createProps: CreatePropsFn
        let release: ReleaseFn
    }

    /// IOKit 不在公开 SDK 头文件里，运行时用 dlopen/dlsym 取函数指针
    private static let iokit: IOKit? = {
        let paths = ["/System/Library/Frameworks/IOKit.framework/IOKit",
                     "/System/Library/PrivateFrameworks/IOKit.framework/IOKit"]
        var handle: UnsafeMutableRawPointer? = paths.lazy.compactMap { dlopen($0, RTLD_NOW) }.first
        if handle == nil { handle = dlopen(nil, RTLD_NOW) }
        guard let h = handle,
              let m = dlsym(h, "IOServiceMatching"),
              let g = dlsym(h, "IOServiceGetMatchingService"),
              let c = dlsym(h, "IORegistryEntryCreateCFProperties"),
              let r = dlsym(h, "IOObjectRelease") else { return nil }
        return IOKit(matching: unsafeBitCast(m, to: MatchingFn.self),
                     getService: unsafeBitCast(g, to: GetServiceFn.self),
                     createProps: unsafeBitCast(c, to: CreatePropsFn.self),
                     release: unsafeBitCast(r, to: ReleaseFn.self))
    }()

    func refresh() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let state = UIDevice.current.batteryState
        var snap = BatterySnapshot()
        snap.isCharging = state == .charging || state == .full

        guard let io = Self.iokit else {
            snap.errorText = "无法加载 IOKit，电池信息暂不可用"
            snapshot = snap
            return
        }
        // 依次尝试几个电池服务名，取第一个能读出属性的
        var raw: [String: Any]?
        var debugParts: [String] = []
        for name in ["AppleSmartBattery", "IOPMPowerSource"] {
            guard let dictPtr = name.withCString({ io.matching($0) }) else {
                debugParts.append("\(name):匹配失败")
                continue
            }
            // IOServiceGetMatchingService 接管并释放 matching 字典的 +1 引用，这里传裸指针
            let service = io.getService(0, dictPtr)
            guard service != 0 else {
                debugParts.append("\(name):无服务")
                continue
            }
            var propsPtr: UnsafeMutableRawPointer?
            // allocator 传 nil 等价于 kCFAllocatorDefault
            let kr = io.createProps(service, &propsPtr, nil, 0)
            io.release(service)
            guard kr == 0, let p = propsPtr else {
                debugParts.append("\(name):kr=\(kr)")
                continue
            }
            // 属性字典是 +1 返回，takeRetainedValue 把这份引用交给 ARC 释放一次
            let cfProps = Unmanaged<CFDictionary>.fromOpaque(p).takeRetainedValue()
            let dict = (cfProps as NSDictionary) as? [String: Any] ?? [:]
            debugParts.append("\(name):键=\(dict.count)")
            if raw == nil, !dict.isEmpty {
                raw = dict
                let sampleKeys = dict.keys.sorted().prefix(6).joined(separator: ",")
                debugParts.append("样例:\(sampleKeys)")
            }
        }
        snap.debugText = debugParts.joined(separator: " ")
        guard let raw else {
            snap.errorText = "读不到电池属性（系统可能限制第三方 App 访问 IOKit）"
            snapshot = snap
            return
        }

        snap.currentCapacity = intValue(raw, "CurrentCapacity") ?? intValue(raw, "AppleRawCurrentCapacity")
        snap.designCapacity = intValue(raw, "DesignCapacity")
        snap.maxCapacity = intValue(raw, "MaxCapacity") ?? intValue(raw, "NominalChargeCapacity")
        snap.cycleCount = intValue(raw, "CycleCount")
        snap.voltageMv = intValue(raw, "Voltage")
        snap.amperageMa = signedIntValue(raw, "Amperage") ?? signedIntValue(raw, "InstantAmperage")
        if let temp = intValue(raw, "Temperature") {
            // 电池属性里的温度单位是 0.1K，换算成摄氏度并做合理范围校验
            let celsius = Double(temp) / 10 - 273.15
            if celsius > -10, celsius < 80 { snap.temperatureC = celsius }
        }
        if let charging = raw["IsCharging"] as? Bool { snap.isCharging = charging }
        snapshot = snap
    }

    private func intValue(_ props: [String: Any], _ key: String) -> Int? {
        (props[key] as? NSNumber)?.intValue
    }

    /// 个别键（如 Amperage）在字典里存成无符号数，负数会变成很大的正整数，这里转回有符号
    private func signedIntValue(_ props: [String: Any], _ key: String) -> Int? {
        guard let n = props[key] as? NSNumber else { return nil }
        let v = n.int64Value
        if v > Int32.max { return Int(Int32(truncatingIfNeeded: v)) }
        return Int(v)
    }
}
