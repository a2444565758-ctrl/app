import ActivityKit
import Foundation

struct NetSpeedAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var down: String
        var up: String
        var totalDown: String
        var totalUp: String
        var iface: String
        var downCompact: String = ""
    }

    var title: String = "网速"
    /// 双活动轮换实验里用来标记"备用"活动：锁屏只显示一条空占位，灵动岛照常显示
    var isBackup: Bool? = nil
}
