import Foundation
import UIKit

@MainActor
final class AppUpdater: NSObject, ObservableObject {
    static let shared = AppUpdater()

    nonisolated static let releaseAPIURL = URL(string: "https://api.github.com/repos/Tticc/WPA/releases/tags/latest")!
    nonisolated static let directIPADownloadURL = URL(string: "https://github.com/Tticc/WPA/releases/download/latest/WPA.ipa")!
    nonisolated static let ipaFileName = "WPA.ipa"

    @Published private(set) var isChecking = false
    @Published private(set) var isDownloading = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var downloadedBytes: Int64 = 0
    @Published private(set) var totalBytes: Int64 = 0

    @Published private(set) var remoteUpdatedAt: Date?
    @Published private(set) var remoteSizeBytes: Int64 = 0
    @Published private(set) var remoteDownloadURL: URL?

    @Published private(set) var localIPASizeBytes: Int64?
    @Published private(set) var localIPAModifiedAt: Date?

    @Published private(set) var statusMessage: String = ""
    @Published private(set) var errorMessage: String = ""

    private var downloadSession: URLSession?
    private var activeTask: URLSessionDownloadTask?

    private override init() {
        super.init()
        refreshLocalIPAStatus()
    }

    nonisolated static var localIPAURL: URL {
        FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)
            .first!
            .appendingPathComponent(ipaFileName)
    }

    var currentVersionDescription: String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "v\(ver) (Build \(build))"
    }

    func refreshLocalIPAStatus() {
        let url = Self.localIPAURL
        guard FileManager.default.fileExists(atPath: url.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            localIPASizeBytes = nil
            localIPAModifiedAt = nil
            return
        }
        localIPASizeBytes = (attrs[.size] as? NSNumber)?.int64Value
        localIPAModifiedAt = attrs[.modificationDate] as? Date
    }

    func checkLatestRelease() async {
        guard !isChecking else { return }
        isChecking = true
        errorMessage = ""
        defer { isChecking = false }

        do {
            var req = URLRequest(url: Self.releaseAPIURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("WPA-iOS", forHTTPHeaderField: "User-Agent")

            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                errorMessage = "检查失败（HTTP \(code)），请确认网络/代理已开启"
                return
            }

            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            guard let asset = release.assets.first(where: { $0.name.lowercased().hasSuffix(".ipa") }) else {
                errorMessage = "未在 latest Release 中找到 .ipa 文件"
                return
            }

            remoteSizeBytes = asset.size
            remoteDownloadURL = URL(string: asset.browserDownloadUrl) ?? Self.directIPADownloadURL
            remoteUpdatedAt = Self.parseISO8601(asset.updatedAt) ?? Self.parseISO8601(release.publishedAt)

            if let updated = remoteUpdatedAt {
                statusMessage = "云端最新构建：\(Self.formatDate(updated))（\(Self.formatBytes(asset.size))）"
            } else {
                statusMessage = "已获取到云端安装包（\(Self.formatBytes(asset.size))）"
            }
        } catch {
            errorMessage = "检查更新失败：\(error.localizedDescription)"
        }
    }

    func downloadAndOverwriteIPA() {
        guard !isDownloading else { return }
        errorMessage = ""
        statusMessage = "正在连接 GitHub 下载最新安装包..."
        isDownloading = true
        progress = 0
        downloadedBytes = 0
        totalBytes = remoteSizeBytes

        let targetURL = remoteDownloadURL ?? Self.directIPADownloadURL
        var req = URLRequest(url: targetURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        req.setValue("WPA-iOS", forHTTPHeaderField: "User-Agent")

        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        downloadSession = session

        let task = session.downloadTask(with: req)
        activeTask = task
        task.resume()
    }

    func cancelDownload() {
        activeTask?.cancel()
        activeTask = nil
        downloadSession?.invalidateAndCancel()
        downloadSession = nil
        isDownloading = false
        statusMessage = "已取消下载"
    }

    func deleteLocalIPA() {
        let url = Self.localIPAURL
        try? FileManager.default.removeItem(at: url)
        refreshLocalIPAStatus()
        statusMessage = "已删除本地安装包"
    }

    func openSideStoreApp() {
        guard let url = URL(string: "sidestore://") else { return }
        UIApplication.shared.open(url) { [weak self] ok in
            if !ok {
                Task { @MainActor in
                    self?.errorMessage = "未能拉起 SideStore，请手动切换到 SideStore 安装"
                }
            }
        }
    }

    func installViaSideStoreURL() {
        let raw = (remoteDownloadURL ?? Self.directIPADownloadURL).absoluteString
        guard let encoded = raw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "sidestore://install?url=\(encoded)") else {
            return
        }
        UIApplication.shared.open(url) { [weak self] ok in
            if !ok {
                Task { @MainActor in
                    self?.errorMessage = "未能拉起 SideStore 在线安装，请改用「下载并覆盖安装包」"
                }
            }
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    static func formatDate(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm"
        return fmt.string(from: date)
    }

    private static func parseISO8601(_ str: String?) -> Date? {
        guard let str, !str.isEmpty else { return nil }
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: str) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: str)
    }
}

extension AppUpdater: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.downloadedBytes = totalBytesWritten
            if totalBytesExpectedToWrite > 0 {
                self.totalBytes = totalBytesExpectedToWrite
                self.progress = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
                let pct = Int((self.progress * 100).rounded())
                self.statusMessage = "正在下载 \(pct)%（\(Self.formatBytes(totalBytesWritten)) / \(Self.formatBytes(totalBytesExpectedToWrite))）"
            } else {
                self.statusMessage = "正在下载（已接收 \(Self.formatBytes(totalBytesWritten))）"
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let code = http.statusCode
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.errorMessage = "下载失败（HTTP \(code)），未覆盖原有文件"
            }
            return
        }

        // 校验文件大小与 ZIP 文件头（PK），防止网络劫持或错误页覆盖原有安装包
        let attrs = try? FileManager.default.attributesOfItem(atPath: location.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        var header: Data?
        if let handle = try? FileHandle(forReadingFrom: location) {
            header = try? handle.read(upToCount: 2)
            try? handle.close()
        }
        guard size > 100_000,
              let header,
              header.count == 2,
              header[0] == 0x50, header[1] == 0x4B else {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.errorMessage = "下载到的文件不是有效的 .ipa 安装包，已取消覆盖"
            }
            return
        }

        let fm = FileManager.default
        let dest = Self.localIPAURL
        do {
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.moveItem(at: location, to: dest)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.progress = 1.0
                self.refreshLocalIPAStatus()
                self.statusMessage = "已覆盖保存至「文件 → 我的 iPhone → WPA → WPA.ipa」（\(Self.formatBytes(size))）"
            }
        } catch {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.errorMessage = "写入文件失败：\(error.localizedDescription)"
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isDownloading = false
            self.activeTask = nil
            self.downloadSession?.finishTasksAndInvalidate()
            self.downloadSession = nil

            if let error {
                let nsErr = error as NSError
                if nsErr.code != NSURLErrorCancelled {
                    self.errorMessage = "下载中断：\(error.localizedDescription)"
                }
            }
        }
    }
}

private struct GitHubRelease: Decodable {
    let publishedAt: String?
    let assets: [GitHubAsset]

    enum CodingKeys: String, CodingKey {
        case publishedAt = "published_at"
        case assets
    }
}

private struct GitHubAsset: Decodable {
    let name: String
    let size: Int64
    let updatedAt: String?
    let browserDownloadUrl: String

    enum CodingKeys: String, CodingKey {
        case name
        case size
        case updatedAt = "updated_at"
        case browserDownloadUrl = "browser_download_url"
    }
}
