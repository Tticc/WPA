import Foundation
import Network
import UIKit

@MainActor
final class DebugLogStore: ObservableObject {
    static let shared = DebugLogStore()

    @Published private(set) var logs: [String] = []
    @Published private(set) var networkSummary: String = "检测中..."
    @Published private(set) var probeReport: String = ""
    @Published private(set) var isProbing: Bool = false

    private let maxEntries = 180
    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.tticc.wpa.netmon")
    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private init() {
        startNetworkMonitor()
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.record("APP", "切回前台 willEnterForeground · \(self.networkSummary)")
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.record("APP", "切入后台 didEnterBackground")
            }
        }
    }

    nonisolated static func log(_ tag: String, _ message: String) {
        Task { @MainActor in
            DebugLogStore.shared.record(tag, message)
        }
    }

    func record(_ tag: String, _ message: String) {
        let ts = timeFormatter.string(from: Date())
        let line = "[\(ts)] [\(tag)] \(message)"
        logs.append(line)
        if logs.count > maxEntries {
            logs.removeFirst(logs.count - maxEntries)
        }
    }

    func clearLogs() {
        logs.removeAll()
        probeReport = ""
    }

    func buildClipboardReport(currentServerURL: String) -> String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        var header = [
            "=== WPA Debug 诊断报告 ===",
            "版本: v\(ver) (Build \(build))",
            "当前服务地址: \(currentServerURL)",
            "当前网络路径: \(networkSummary)"
        ]
        if !probeReport.isEmpty {
            header.append("--- 一键诊断结果 ---")
            header.append(probeReport)
        }
        header.append("--- 最近日志 (\(logs.count) 条) ---")
        header.append(contentsOf: logs)
        return header.joined(separator: "\n")
    }

    func runOneClickProbe(currentServerURL: String) async {
        guard !isProbing else { return }
        isProbing = true
        defer { isProbing = false }

        var lines: [String] = []
        lines.append("网络路径: \(networkSummary)")

        let domainBase = ReaderSettings.defaultServerURL
        let ipBase = ReaderSettings.defaultDirectIPServerURL

        lines.append(await probeEndpoint(label: "HTTPS域名(/health)", urlStr: domainBase + "/health"))
        lines.append(await probeEndpoint(label: "内网IP(/health)", urlStr: ipBase + "/health"))
        lines.append(await probeEndpoint(label: "当前地址(/api/books)", urlStr: currentServerURL + "/api/books"))

        let report = lines.joined(separator: "\n")
        probeReport = report
        record("PROBE", report.replacingOccurrences(of: "\n", with: " | "))
    }

    private func probeEndpoint(label: String, urlStr: String) async -> String {
        guard let url = URL(string: urlStr) else {
            return "\(label): URL无效"
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 10
        let tempSession = URLSession(configuration: cfg)
        defer { tempSession.invalidateAndCancel() }

        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let start = Date()
        do {
            let (data, resp) = try await tempSession.data(for: req)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            return "\(label): HTTP \(code) · \(ms)ms · \(data.count)B"
        } catch {
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            let nsErr = error as NSError
            return "\(label): 失败 (\(ms)ms) · \(nsErr.domain)(\(nsErr.code)) \(nsErr.localizedDescription)"
        }
    }

    private func startNetworkMonitor() {
        monitor.pathUpdateHandler = { [weak self] path in
            let statusStr: String
            switch path.status {
            case .satisfied: statusStr = "可用"
            case .unsatisfied: statusStr = "无网络"
            case .requiresConnection: statusStr = "需建立连接"
            @unknown default: statusStr = "未知"
            }
            let ifaces = path.availableInterfaces.map { iface -> String in
                switch iface.type {
                case .wifi: return "WiFi(\(iface.name))"
                case .cellular: return "蜂窝(\(iface.name))"
                case .wiredEthernet: return "有线(\(iface.name))"
                case .loopback: return "回环(\(iface.name))"
                case .other: return "VPN/隧道(\(iface.name))"
                @unknown default: return iface.name
                }
            }
            let summary = "\(statusStr) · \(ifaces.isEmpty ? "无接口" : ifaces.joined(separator: ", "))"
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.networkSummary != summary {
                    self.networkSummary = summary
                    self.record("NET", "路径变化 -> \(summary)")
                }
            }
        }
        monitor.start(queue: monitorQueue)
    }
}
