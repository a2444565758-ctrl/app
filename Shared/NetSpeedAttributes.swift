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
}

extension NetSpeedAttributes.ContentState {
    /// 紧凑胶囊左侧显示的短文本：只要下行，如 5K/s、1.2M/s、500B/s
    var downCompactPerSecond: String {
        let s = downCompact.isEmpty ? "0" : downCompact
        if let last = s.last, last.isLetter {
            return s + "/s"
        }
        return s == "0" ? "0B/s" : s + "B/s"
    }
}
