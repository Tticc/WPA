import Foundation
import UserNotifications

enum AppTab: Int, CaseIterable, Hashable {
    case agent = 0
    case bookshelf = 1
    case learning = 2
    case settings = 3

    var title: String {
        switch self {
        case .agent: return "Agent"
        case .bookshelf: return "书架"
        case .learning: return "学习"
        case .settings: return "设置"
        }
    }

    var systemImage: String {
        switch self {
        case .agent: return "sparkles"
        case .bookshelf: return "books.vertical.fill"
        case .learning: return "graduationcap.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

enum LearningChannel: String, CaseIterable, Identifiable {
    case vocab
    case translate
    case vps
    case web

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vocab: return "词本"
        case .translate: return "翻译"
        case .vps: return "VPS"
        case .web: return "网页"
        }
    }

    var systemImage: String {
        switch self {
        case .vocab: return "character.book.closed.fill"
        case .vps: return "server.rack"
        case .web: return "globe"
        case .translate:
            if #available(iOS 18.0, *) {
                return "translate"
            }
            return "character.bubble.fill"
        }
    }
}

@MainActor
final class NotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    @Published var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published var pendingTab: AppTab?
    @Published var isTabBarHidden: Bool = false
    @Published var pendingLearningChannel: LearningChannel?
    @Published var pendingOpenWordId: Int?
    @Published var pendingOpenWordSeq: Int?
    @Published var pendingReviewMode: Bool = false
    @Published var returnToBookshelfToken: UUID?

    private let center = UNUserNotificationCenter.current()

    private override init() {
        super.init()
        center.delegate = self
    }

    func refreshPermissionStatus() async {
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    func requestPermission() async -> Bool {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            await refreshPermissionStatus()
            return granted
        } catch {
            return false
        }
    }

    /// 免费个人账号无法接收远程 APNs，使用系统原生本地通知提前排程未来 7 天早晚单词提醒（100% 离线可靠）
    func scheduleVocabReminders(
        words: [VocabWord],
        enabled: Bool,
        morningHour: Int,
        morningMinute: Int,
        eveningHour: Int,
        eveningMinute: Int
    ) async {
        center.removePendingNotificationRequests(withIdentifiers: pendingVocabIdentifiers())
        guard enabled else { return }

        let granted = await requestPermission()
        guard granted else { return }

        let pool = words.filter { !$0.isMastered }
        let candidates = pool.isEmpty ? words : pool

        let slots: [(String, Int, Int)] = [
            ("morning", morningHour, morningMinute),
            ("evening", eveningHour, eveningMinute)
        ]

        let calendar = Calendar.current
        let now = Date()

        if candidates.isEmpty {
            // 词库尚未拉取时兜底每日固定提醒
            for (tag, hour, minute) in slots {
                var comps = DateComponents()
                comps.hour = hour
                comps.minute = minute
                let content = UNMutableNotificationContent()
                content.title = "每日单词打卡"
                content.body = "打开 WPA，抽取并复习今日核心词汇"
                content.sound = .default
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
                let req = UNNotificationRequest(identifier: "wpa_vocab_daily_\(tag)", content: content, trigger: trigger)
                try? await center.add(req)
            }
            return
        }

        // 排好未来 7 天（共 14 条）不重复单词提醒
        var idx = 0
        for dayOffset in 0..<7 {
            guard let targetDay = calendar.date(byAdding: .day, value: dayOffset, to: now) else { continue }
            for (slotTag, hour, minute) in slots {
                var comps = calendar.dateComponents([.year, .month, .day], from: targetDay)
                comps.hour = hour
                comps.minute = minute
                comps.second = 0
                guard let fireDate = calendar.date(from: comps), fireDate > now else { continue }

                let word = candidates[idx % candidates.count]
                idx += 1

                let content = UNMutableNotificationContent()
                content.title = "每日词汇 · \(word.word) [\(word.level.uppercased())]"
                let phone = word.displayPhonetic.isEmpty ? "" : "\(word.displayPhonetic) "
                content.body = "\(phone)\(word.summary)"
                content.sound = .default
                content.userInfo = ["word_id": word.id]

                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                let req = UNNotificationRequest(
                    identifier: "wpa_vocab_day\(dayOffset)_\(slotTag)",
                    content: content,
                    trigger: trigger
                )
                try? await center.add(req)
            }
        }
    }

    func sendTestNotificationNow(word: VocabWord?) async {
        let granted = await requestPermission()
        guard granted else { return }

        let content = UNMutableNotificationContent()
        if let w = word {
            content.title = "测试提醒 · \(w.word)"
            content.body = "\(w.displayPhonetic) \(w.summary)"
            content.userInfo = ["word_id": w.id]
        } else {
            content.title = "WPA · 本地通知已就绪"
            content.body = "每天将按设定时间在锁屏推送词卡提醒"
        }
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)
        let req = UNNotificationRequest(identifier: "wpa_vocab_test_now", content: content, trigger: trigger)
        try? await center.add(req)
    }

    func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "wpa" else { return }
        let rawHost = (url.host ?? "").lowercased()
        let rawPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let route = rawHost.isEmpty ? rawPath : rawHost

        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func queryValue(_ name: String) -> String? {
            items.first(where: { $0.name.lowercased() == name })?.value
        }

        switch route {
        case "agent":
            pendingTab = .agent
        case "bookshelf", "home", "":
            returnToBookshelfToken = UUID()
            pendingTab = .bookshelf
        case "vocab":
            pendingReviewMode = (queryValue("mode")?.lowercased() == "review")
            if let idStr = queryValue("id"), let wordId = Int(idStr), wordId > 0 {
                pendingOpenWordSeq = nil
                pendingOpenWordId = wordId
            } else if let seqStr = queryValue("seq"), let seq = Int(seqStr), seq > 0 {
                pendingOpenWordId = nil
                pendingOpenWordSeq = seq
            }
            pendingLearningChannel = .vocab
            pendingTab = .learning
        case "translate":
            pendingLearningChannel = .translate
            pendingTab = .learning
        case "web":
            pendingLearningChannel = .web
            pendingTab = .learning
        case "learn", "learning":
            pendingTab = .learning
        case "settings":
            pendingTab = .settings
        default:
            break
        }
    }

    private func pendingVocabIdentifiers() -> [String] {
        var ids = ["wpa_vocab_daily_morning", "wpa_vocab_daily_evening", "wpa_vocab_test_now"]
        for d in 0..<7 {
            ids.append("wpa_vocab_day\(d)_morning")
            ids.append("wpa_vocab_day\(d)_evening")
        }
        return ids
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let wordId = response.notification.request.content.userInfo["word_id"] as? Int
        Task { @MainActor in
            if let wordId {
                self.pendingOpenWordId = wordId
                self.pendingLearningChannel = .vocab
                self.pendingTab = .learning
            }
        }
    }
}
