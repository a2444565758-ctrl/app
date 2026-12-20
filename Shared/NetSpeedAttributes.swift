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
