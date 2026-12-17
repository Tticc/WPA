import Foundation

struct VPSMetrics: Decodable, Sendable {
    let download: Double
    let upload: Double
    let cpu: Double
    let memory: Double
    let disk: Double
    let traffic: Traffic?

    struct Traffic: Decodable, Sendable {
        let quota: Double
        let rx: Double
        let tx: Double
        let partial: Bool
        let updatedAt: TimeInterval
        let days: [Day]

        var used: Double { rx + tx }
        var remaining: Double { max(0, quota - used) }
        var fraction: Double { quota > 0 ? used / quota : 0 }
    }

    struct Day: Decodable, Sendable, Identifiable {
        let date: String
        let rx: Double?
        let tx: Double?

        var id: String { date }
        var label: String { date.suffix(5).replacingOccurrences(of: "-", with: "/") }
    }

    static func size(_ bytes: Double) -> String {
        let value: Double
        let unit: String
        switch bytes {
        case 1e12...: (value, unit) = (bytes / 1e12, "TB")
        case 1e9...: (value, unit) = (bytes / 1e9, "GB")
        case 1e6...: (value, unit) = (bytes / 1e6, "MB")
        case 1e3...: (value, unit) = (bytes / 1e3, "KB")
        default: (value, unit) = (bytes, "B")
        }
        return value.formatted(.number.precision(.fractionLength(0...2))) + " " + unit
    }
}
