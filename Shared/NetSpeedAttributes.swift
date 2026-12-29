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
    /// 紧凑胶囊左侧显示的短文本：只要下行、不带 /s（如 0B、123B、500K、12.3M）；
    /// 视图里配固定宽度框，避免数值变大时把灵动岛撑长挡住运营商信号格
    var downCompactPerSecond: String {
        let s = downCompact.isEmpty ? "0" : downCompact
        if let last = s.last, last.isLetter {
            return s
        }
        return s + "B"
    }
}
