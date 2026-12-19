import Foundation

/// 跨平台可测的星期枚举（与 AlarmKit 的 `Locale.Weekday` 双向映射）。
enum AgentAlarmWeekday: String, CaseIterable, Codable, Hashable, Sendable {
    case monday
    case tuesday
    case wednesday
    case thursday
    case friday
    case saturday
    case sunday

    var sortOrder: Int {
        switch self {
        case .monday: return 1
        case .tuesday: return 2
        case .wednesday: return 3
        case .thursday: return 4
        case .friday: return 5
        case .saturday: return 6
        case .sunday: return 7
        }
    }

    var chineseShortName: String {
        switch self {
        case .monday: return "周一"
        case .tuesday: return "周二"
        case .wednesday: return "周三"
        case .thursday: return "周四"
        case .friday: return "周五"
        case .saturday: return "周六"
        case .sunday: return "周日"
        }
    }

    var chineseSingleChar: String {
        switch self {
        case .monday: return "一"
        case .tuesday: return "二"
        case .wednesday: return "三"
        case .thursday: return "四"
        case .friday: return "五"
        case .saturday: return "六"
        case .sunday: return "日"
        }
    }

    static func parse(_ raw: String) -> AgentAlarmWeekday? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "monday", "mon", "1", "一", "周一", "星期一", "礼拜一":
            return .monday
        case "tuesday", "tue", "tues", "2", "二", "周二", "星期二", "礼拜二":
            return .tuesday
        case "wednesday", "wed", "3", "三", "周三", "星期三", "礼拜三":
            return .wednesday
        case "thursday", "thu", "thur", "thurs", "4", "四", "周四", "星期四", "礼拜四":
            return .thursday
        case "friday", "fri", "5", "五", "周五", "星期五", "礼拜五":
            return .friday
        case "saturday", "sat", "6", "六", "周六", "星期六", "礼拜六":
            return .saturday
        case "sunday", "sun", "7", "0", "日", "天", "周日", "周天", "星期日", "星期天", "礼拜日", "礼拜天":
            return .sunday
        default:
            return nil
        }
    }
}

enum AgentAlarmTimeFormatting {
    static func formatDateTime(_ date: Date, timeZone: TimeZone = .current, includeSeconds: Bool = false) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = timeZone
        formatter.dateFormat = includeSeconds ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    static func formatHourMinute(hour: Int, minute: Int) -> String {
        String(format: "%02d:%02d", hour, minute)
    }

    static func formatDelay(seconds: Int) -> String {
        if seconds < 60 {
            return "\(seconds) 秒后"
        }
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let secs = seconds % 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) 小时") }
        if minutes > 0 { parts.append("\(minutes) 分钟") }
        if secs > 0 { parts.append("\(secs) 秒") }
        return parts.joined(separator: " ") + "后"
    }
}

enum AgentAlarmScheduleSpec: Codable, Equatable, Sendable {
    case fixed(Date)
    case relative(hour: Int, minute: Int, weekdays: [AgentAlarmWeekday])

    func describe(timeZone: TimeZone = .current) -> String {
        switch self {
        case .fixed(let date):
            let calendar = Self.makeCalendar(timeZone: timeZone)
            let secs = calendar.component(.second, from: date)
            let formatted = AgentAlarmTimeFormatting.formatDateTime(
                date,
                timeZone: timeZone,
                includeSeconds: secs != 0
            )
            return "\(formatted)（一次性）"
        case .relative(let hour, let minute, let weekdays):
            let hm = AgentAlarmTimeFormatting.formatHourMinute(hour: hour, minute: minute)
            let sortedUnique = Array(Set(weekdays)).sorted { $0.sortOrder < $1.sortOrder }
            if sortedUnique.isEmpty {
                return "\(hm)（一次性）"
            }
            if sortedUnique.count == 7 {
                return "每天 \(hm)"
            }
            let dayText = sortedUnique.map(\.chineseSingleChar).joined(separator: "、")
            return "每周\(dayText) \(hm)"
        }
    }

    private static func makeCalendar(timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}

struct AgentAlarmCreateRequest: Equatable, Sendable {
    let label: String
    let schedule: AgentAlarmScheduleSpec
    let relativeDelaySeconds: Int?

    func summaryText(timeZone: TimeZone = .current) -> String {
        if let delay = relativeDelaySeconds, case .fixed(let targetDate) = schedule {
            let secs = Self.makeCalendar(timeZone: timeZone).component(.second, from: targetDate)
            let formatted = AgentAlarmTimeFormatting.formatDateTime(
                targetDate,
                timeZone: timeZone,
                includeSeconds: secs != 0
            )
            return "\(label) · \(AgentAlarmTimeFormatting.formatDelay(seconds: delay))（\(formatted)）"
        }
        return "\(label) · \(schedule.describe(timeZone: timeZone))"
    }

    private static func makeCalendar(timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}

enum AgentAlarmError: LocalizedError, Equatable, Sendable {
    case unsupportedOS
    case permissionDenied
    case invalidArguments(String)
    case alarmNotFound(UUID)
    case systemFailure(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "当前系统版本不支持 AlarmKit（需要 iOS 26.0 及以上）。"
        case .permissionDenied:
            return "未获得系统闹钟权限，请在 iOS「设置 → WPA」中开启闹钟权限后重试。"
        case .invalidArguments(let detail):
            return "闹钟参数错误：\(detail)"
        case .alarmNotFound(let id):
            return "未找到 ID 为 \(id.uuidString) 的 WPA 闹钟，请先调用 list_alarms 确认现有闹钟。"
        case .systemFailure(let detail):
            return "系统闹钟操作失败：\(detail)"
        }
    }
}

enum AgentAlarmRequestParser {
    static let defaultLabel = "WPA 闹钟"
    static let maxLabelLength = 60
    static let minDelaySeconds = 5
    static let maxDelaySeconds = 7 * 86_400

    static func parse(
        _ arguments: AgentJSONValue,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> AgentAlarmCreateRequest {
        let label = sanitizeLabel(arguments["label"]?.stringValue)

        let hasAfterMinutes = isPresent(arguments["after_minutes"])
        let hasAfterSeconds = isPresent(arguments["after_seconds"])
        let hasHour = isPresent(arguments["hour"])
        let hasMinute = isPresent(arguments["minute"])
        let hasTime = isPresentNonEmptyString(arguments["time"])
        let hasDate = isPresentNonEmptyString(arguments["date"])
        let hasWeekdays = isPresent(arguments["weekdays"])

        if hasAfterMinutes || hasAfterSeconds {
            if hasHour || hasMinute || hasTime || hasDate || hasWeekdays {
                throw AgentAlarmError.invalidArguments("相对延时（after_minutes / after_seconds）不能与 hour / minute / time / date / weekdays 同时使用。")
            }
            var totalSeconds = 0
            if hasAfterMinutes {
                guard let mins = arguments["after_minutes"]?.doubleValue, mins.isFinite, mins >= 0 else {
                    throw AgentAlarmError.invalidArguments("after_minutes 必须为非负数字。")
                }
                let scaled = (mins * 60.0).rounded()
                guard scaled >= 0, scaled <= Double(maxDelaySeconds) else {
                    throw AgentAlarmError.invalidArguments("延时范围须在 \(minDelaySeconds) 秒至 7 天之间。")
                }
                totalSeconds += Int(scaled)
            }
            if hasAfterSeconds {
                guard let secs = arguments["after_seconds"]?.intValue, secs >= 0 else {
                    throw AgentAlarmError.invalidArguments("after_seconds 必须为非负整数。")
                }
                guard secs <= maxDelaySeconds else {
                    throw AgentAlarmError.invalidArguments("延时范围须在 \(minDelaySeconds) 秒至 7 天之间。")
                }
                totalSeconds += secs
            }
            guard (minDelaySeconds...maxDelaySeconds).contains(totalSeconds) else {
                throw AgentAlarmError.invalidArguments("延时范围须在 \(minDelaySeconds) 秒至 7 天之间。")
            }
            let targetDate = now.addingTimeInterval(TimeInterval(totalSeconds))
            return AgentAlarmCreateRequest(
                label: label,
                schedule: .fixed(targetDate),
                relativeDelaySeconds: totalSeconds
            )
        }

        let (hour, minute) = try parseHourMinute(arguments, hasHour: hasHour, hasMinute: hasMinute, hasTime: hasTime)
        let weekdays = try parseWeekdays(arguments["weekdays"])

        if let rawDate = arguments["date"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDate.isEmpty {
            guard weekdays.isEmpty else {
                throw AgentAlarmError.invalidArguments("指定具体日期（date）时不能同时设置重复星期（weekdays）。")
            }
            let (year, month, day) = try parseStrictDate(rawDate, calendar: calendar)
            var components = DateComponents()
            components.year = year
            components.month = month
            components.day = day
            components.hour = hour
            components.minute = minute
            components.second = 0
            guard let targetDate = calendar.date(from: components) else {
                throw AgentAlarmError.invalidArguments("无法根据日期 \(rawDate) 与时间 \(AgentAlarmTimeFormatting.formatHourMinute(hour: hour, minute: minute)) 生成有效时刻。")
            }
            guard targetDate > now else {
                throw AgentAlarmError.invalidArguments("指定时间已早于当前时间。")
            }
            return AgentAlarmCreateRequest(
                label: label,
                schedule: .fixed(targetDate),
                relativeDelaySeconds: nil
            )
        }

        return AgentAlarmCreateRequest(
            label: label,
            schedule: .relative(hour: hour, minute: minute, weekdays: weekdays),
            relativeDelaySeconds: nil
        )
    }

    private static func sanitizeLabel(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultLabel }
        if trimmed.count > maxLabelLength {
            return String(trimmed.prefix(maxLabelLength))
        }
        return trimmed
    }

    private static func isPresent(_ value: AgentJSONValue?) -> Bool {
        guard let value else { return false }
        if case .null = value { return false }
        return true
    }

    private static func isPresentNonEmptyString(_ value: AgentJSONValue?) -> Bool {
        guard let str = value?.stringValue else { return false }
        return !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func parseHourMinute(
        _ arguments: AgentJSONValue,
        hasHour: Bool,
        hasMinute: Bool,
        hasTime: Bool
    ) throws -> (Int, Int) {
        if hasTime {
            guard !hasHour && !hasMinute else {
                throw AgentAlarmError.invalidArguments("time 与 hour / minute 请二选一，不要同时传入。")
            }
            let raw = (arguments["time"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  (1...2).contains(parts[0].count),
                  parts[1].count == 2,
                  parts[0].allSatisfy({ $0.isASCII && $0.isNumber }),
                  parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
                  let h = Int(parts[0]),
                  let m = Int(parts[1]),
                  (0...23).contains(h),
                  (0...59).contains(m) else {
                throw AgentAlarmError.invalidArguments("time 格式应为 HH:mm（如 07:30 或 21:05）。")
            }
            return (h, m)
        }

        if hasHour || hasMinute {
            guard let h = arguments["hour"]?.intValue else {
                throw AgentAlarmError.invalidArguments("请同时提供整数 hour（0-23）与 minute（0-59）。")
            }
            let m: Int
            if hasMinute {
                guard let parsedMinute = arguments["minute"]?.intValue else {
                    throw AgentAlarmError.invalidArguments("minute 必须为 0-59 的整数。")
                }
                m = parsedMinute
            } else {
                m = 0
            }
            guard (0...23).contains(h), (0...59).contains(m) else {
                throw AgentAlarmError.invalidArguments("hour 须在 0-23 之间，minute 须在 0-59 之间。")
            }
            return (h, m)
        }

        throw AgentAlarmError.invalidArguments("请提供延时（after_minutes / after_seconds）或定时时间（time 或 hour + minute）。")
    }

    private static func parseWeekdays(_ value: AgentJSONValue?) throws -> [AgentAlarmWeekday] {
        guard let value else { return [] }
        if case .null = value { return [] }
        guard let items = value.arrayValue else {
            throw AgentAlarmError.invalidArguments("weekdays 必须是星期名称数组（如 [\"monday\", \"wednesday\"]）。")
        }
        var result: Set<AgentAlarmWeekday> = []
        for item in items {
            guard let str = item.stringValue, let day = AgentAlarmWeekday.parse(str) else {
                throw AgentAlarmError.invalidArguments("weekdays 包含无法识别的星期值：\(item.stringify(prettyPrinted: false))")
            }
            result.insert(day)
        }
        return result.sorted { $0.sortOrder < $1.sortOrder }
    }

    private static func parseStrictDate(_ raw: String, calendar: Calendar) throws -> (Int, Int, Int) {
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4,
              parts[1].count == 2,
              parts[2].count == 2,
              parts.allSatisfy({ part in part.allSatisfy { $0.isASCII && $0.isNumber } }),
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1...12).contains(month),
              (1...31).contains(day) else {
            throw AgentAlarmError.invalidArguments("date 格式应为 YYYY-MM-DD（如 2026-12-20）。")
        }
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        guard let probe = calendar.date(from: comps) else {
            throw AgentAlarmError.invalidArguments("date \(raw) 不是有效的日历日期。")
        }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: probe)
        guard roundTrip.year == year && roundTrip.month == month && roundTrip.day == day else {
            throw AgentAlarmError.invalidArguments("date \(raw) 不是有效的日历日期。")
        }
        return (year, month, day)
    }
}

struct AgentAlarmRecord: Codable, Equatable, Sendable {
    let id: UUID
    let label: String
    let schedule: AgentAlarmScheduleSpec?
    let stateText: String
    let createdAt: Date?

    func formattedLine(timeZone: TimeZone = .current) -> String {
        let scheduleText = schedule?.describe(timeZone: timeZone) ?? "时间未知"
        return "- [\(stateText)] \(label) | \(scheduleText) | ID: \(id.uuidString)"
    }
}

protocol AgentAlarmBackend: Sendable {
    func listAlarms() async throws -> [AgentAlarmRecord]
    func scheduleAlarm(_ request: AgentAlarmCreateRequest, now: Date) async throws -> AgentAlarmRecord
    func cancelAlarm(id: UUID) async throws -> AgentAlarmRecord?
}

struct AgentAlarmMetadataEntry: Codable, Equatable, Sendable {
    let label: String
    let createdAt: Date
}

/// AlarmKit 的 `Alarm` 不回读闹钟标题，此处在沙盒独立路径持久化轻量元信息映射。
final class AgentAlarmMetadataStore: @unchecked Sendable {
    private let lock = NSLock()
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.fileURL = baseDir
                .appendingPathComponent("WPA", isDirectory: true)
                .appendingPathComponent("agent", isDirectory: true)
                .appendingPathComponent("alarms_meta.json")
        }
    }

    func save(id: UUID, label: String, createdAt: Date) {
        lock.lock()
        defer { lock.unlock() }
        var map = loadLocked()
        map[id.uuidString] = AgentAlarmMetadataEntry(label: label, createdAt: createdAt)
        persistLocked(map)
    }

    func entry(for id: UUID) -> AgentAlarmMetadataEntry? {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()[id.uuidString]
    }

    func remove(id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        var map = loadLocked()
        guard map.removeValue(forKey: id.uuidString) != nil else { return }
        persistLocked(map)
    }

    func prune(keeping activeIDs: Set<UUID>) {
        lock.lock()
        defer { lock.unlock() }
        let keepStrings = Set(activeIDs.map(\.uuidString))
        let map = loadLocked()
        let filtered = map.filter { keepStrings.contains($0.key) }
        guard filtered.count != map.count else { return }
        persistLocked(filtered)
    }

    private func loadLocked() -> [String: AgentAlarmMetadataEntry] {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: AgentAlarmMetadataEntry].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func persistLocked(_ map: [String: AgentAlarmMetadataEntry]) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(map) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
