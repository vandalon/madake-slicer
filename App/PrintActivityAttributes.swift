import ActivityKit
import Foundation

struct PrintActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let status: String
        let progress: Int?
        let finishAt: Date?
        let staleLabel: String
        let layerLabel: String?
        let finishLabel: String?
        let pauseReason: String?
    }

    let printer: String
    let serial: String
}
