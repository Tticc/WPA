import Foundation

struct AgentLLMHTTPFailure: LocalizedError, Sendable {
    let statusCode: Int
    let rawMessage: String
    let errorCode: String?
    let parameterError: String
    let model: String?
    let isQuotaExhausted: Bool
    let resetDate: Date?
    let remainingSeconds: TimeInterval?
    let shouldRetry: Bool
    let retryDelaySeconds: Double?
    let userMessage: String

    var errorDescription: String? { userMessage }
}

enum AgentLLMErrorParser {
    static let maxAutoRetryWaitSeconds: TimeInterval = 60
    static let maxReasonableResetSeconds: TimeInterval = 30 * 24 * 3600

    private static let quotaKeywords: [String] = [
        "usage_limit_reached",
        "model_cooldown",
        "insufficient_quota",
        "quota_exceeded",
        "billing_hard_limit_reached",
        "limit_reached",
        "usage limit has been reached",
        "cooling down",
        "额度已用尽",
        "额度不足",
        "配额已用尽",
        "配额不足"
    ]

    static func isRetryableStatus(_ code: Int) -> Bool {
        code == 429 || code == 502 || code == 503 || code == 504 || code == 529
    }

    static func parse(
        statusCode: Int,
        headers: [String: String],
        data: Data,
        requestedModel: String? = nil,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        calendar: Calendar = .current
    ) -> AgentLLMHTTPFailure {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let errorObj = root?["error"] as? [String: Any]
        let rawFallback = root == nil ? truncatedRawText(from: data) : ""
        return buildFailure(
            statusCode: statusCode,
            headers: headers,
            root: root,
            errorObj: errorObj,
            rawFallback: rawFallback,
            requestedModel: requestedModel,
            now: now,
            timeZone: timeZone,
            calendar: calendar
        )
    }

    static func parseEmbeddedError(
        statusCode: Int = 200,
        errorObject: [String: Any],
        requestedModel: String? = nil,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        calendar: Calendar = .current
    ) -> AgentLLMHTTPFailure {
        let embeddedStatus = ["status", "status_code", "code"].compactMap { key in
            errorObject[key].flatMap { Int(String(describing: $0)) }
        }.first { (400...599).contains($0) }
        return buildFailure(
            statusCode: statusCode == 200 ? (embeddedStatus ?? statusCode) : statusCode,
            headers: [:],
            root: ["error": errorObject],
            errorObj: errorObject,
            rawFallback: "",
            requestedModel: requestedModel,
            now: now,
            timeZone: timeZone,
            calendar: calendar
        )
    }

    // MARK: - 核心组装

    private static func buildFailure(
        statusCode: Int,
        headers: [String: String],
        root: [String: Any]?,
        errorObj: [String: Any]?,
        rawFallback: String,
        requestedModel: String?,
        now: Date,
        timeZone: TimeZone,
        calendar: Calendar
    ) -> AgentLLMHTTPFailure {
        let rawMessage = nonEmptyString(errorObj?["message"])
            ?? nonEmptyString(root?["message"])
            ?? rawFallback
        let errorCode = nonEmptyString(errorObj?["code"])
            ?? nonEmptyString(errorObj?["type"])
        let resolvedModel = nonEmptyString(errorObj?["model"])
            ?? nonEmptyString(requestedModel)

        let lowerHeaders = lowercasedHeaders(headers)
        let reset = extractReset(
            errorObj: errorObj,
            root: root,
            lowerHeaders: lowerHeaders,
            now: now
        )

        let signals = [
            errorCode ?? "",
            nonEmptyString(errorObj?["type"]) ?? "",
            nonEmptyString(errorObj?["last_upstream_error"]) ?? "",
            rawMessage
        ].joined(separator: " ").lowercased()
        let matchedQuotaKeyword = quotaKeywords.contains { signals.contains($0) }
        let isQuotaExhausted = (statusCode == 402) || matchedQuotaKeyword

        let remaining = reset?.remainingSeconds
        let shouldRetry = isRetryableStatus(statusCode)
            && !isQuotaExhausted
            && (remaining ?? 0) <= maxAutoRetryWaitSeconds
        let retryDelaySeconds: Double? = {
            guard shouldRetry, let seconds = remaining, seconds > 0 else { return nil }
            return min(max(seconds, 1.0), 15.0)
        }()

        let userMessage = formatUserMessage(
            statusCode: statusCode,
            model: resolvedModel,
            rawMessage: rawMessage,
            isQuotaExhausted: isQuotaExhausted,
            resetDate: reset?.date,
            remainingSeconds: remaining,
            now: now,
            timeZone: timeZone,
            calendar: calendar
        )

        return AgentLLMHTTPFailure(
            statusCode: statusCode,
            rawMessage: rawMessage,
            errorCode: errorCode,
            parameterError: [rawMessage, errorCode, nonEmptyString(errorObj?["param"]), nonEmptyString(root?["error"]),
                             (root?["detail"] as? [[String: Any]])?.first?["msg"] as? String,
                             ((root?["detail"] as? [[String: Any]])?.first?["loc"] as? [String])?.last]
                .compactMap { $0 }.joined(separator: " "),
            model: resolvedModel,
            isQuotaExhausted: isQuotaExhausted,
            resetDate: reset?.date,
            remainingSeconds: remaining,
            shouldRetry: shouldRetry,
            retryDelaySeconds: retryDelaySeconds,
            userMessage: userMessage
        )
    }

    // MARK: - 恢复时间提取

    private static func extractReset(
        errorObj: [String: Any]?,
        root: [String: Any]?,
        lowerHeaders: [String: String],
        now: Date
    ) -> (date: Date, remainingSeconds: TimeInterval)? {
        // 1. 绝对时间戳（Unix 秒/毫秒 或 ISO-8601）
        let absoluteCandidates: [Any?] = [
            errorObj?["resets_at"],
            errorObj?["reset_at"],
            root?["resets_at"],
            root?["reset_at"]
        ]
        for candidate in absoluteCandidates {
            if let date = parseAbsoluteDate(candidate),
               let valid = validateResetDate(date, now: now) {
                return valid
            }
        }

        // 2. 相对秒数（JSON 字段 或 Retry-After 头）
        let secondCandidates: [Any?] = [
            errorObj?["reset_seconds"],
            errorObj?["resets_in_seconds"],
            errorObj?["retry_after"],
            root?["reset_seconds"],
            root?["resets_in_seconds"],
            root?["retry_after"]
        ]
        for candidate in secondCandidates {
            if let seconds = doubleValue(candidate),
               let valid = validateRemainingSeconds(seconds, now: now) {
                return valid
            }
        }
        if let retryAfterRaw = lowerHeaders["retry-after"],
           let valid = parseRetryAfterHeader(retryAfterRaw, now: now) {
            return valid
        }

        // 3. 时长字符串（reset_time 或 x-ratelimit-reset-* 头）
        let durationCandidates: [String?] = [
            nonEmptyString(errorObj?["reset_time"]),
            nonEmptyString(root?["reset_time"]),
            lowerHeaders["x-ratelimit-reset-requests"],
            lowerHeaders["x-ratelimit-reset-tokens"]
        ]
        for candidate in durationCandidates {
            if let text = candidate,
               let seconds = parseDurationString(text),
               let valid = validateRemainingSeconds(seconds, now: now) {
                return valid
            }
        }

        return nil
    }

    private static func validateResetDate(_ date: Date, now: Date) -> (Date, TimeInterval)? {
        let remaining = date.timeIntervalSince(now)
        guard remaining > 0, remaining <= maxReasonableResetSeconds else { return nil }
        return (date, remaining)
    }

    private static func validateRemainingSeconds(_ seconds: TimeInterval, now: Date) -> (Date, TimeInterval)? {
        guard seconds.isFinite, seconds > 0, seconds <= maxReasonableResetSeconds else { return nil }
        return (now.addingTimeInterval(seconds), seconds)
    }

    private static func parseAbsoluteDate(_ raw: Any?) -> Date? {
        if let number = doubleValue(raw), number.isFinite, number > 0 {
            let epochSeconds = number > 1_000_000_000_000 ? (number / 1000.0) : number
            return Date(timeIntervalSince1970: epochSeconds)
        }
        guard let text = nonEmptyString(raw) else { return nil }
        let isoWithFractional = ISO8601DateFormatter()
        isoWithFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoWithFractional.date(from: text) {
            return date
        }
        let isoBasic = ISO8601DateFormatter()
        isoBasic.formatOptions = [.withInternetDateTime]
        return isoBasic.date(from: text)
    }

    private static func parseRetryAfterHeader(_ raw: String, now: Date) -> (Date, TimeInterval)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let seconds = Double(trimmed) {
            return validateRemainingSeconds(seconds, now: now)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: trimmed) {
            return validateResetDate(date, now: now)
        }
        return nil
    }

    /// 解析如 "1h6m20s"、"45m0s"、"500ms"、"2d3h" 的时长字符串；先匹配 ms 再匹配 m。
    static func parseDurationString(_ raw: String) -> TimeInterval? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        let pattern = #"(\d+(?:\.\d+)?)\s*(ms|d|h|m|s)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return nil }

        // 若包含未被单元匹配覆盖的非空白字符，避免把无关文本误解析为时长
        var covered = [Bool](repeating: false, count: nsText.length)
        var total: TimeInterval = 0
        for match in matches {
            let fullRange = match.range
            for idx in fullRange.location..<(fullRange.location + fullRange.length) {
                covered[idx] = true
            }
            guard let value = Double(nsText.substring(with: match.range(at: 1))) else { continue }
            let unit = nsText.substring(with: match.range(at: 2))
            switch unit {
            case "ms": total += value / 1000.0
            case "s": total += value
            case "m": total += value * 60.0
            case "h": total += value * 3600.0
            case "d": total += value * 86_400.0
            default: break
            }
        }
        for idx in 0..<nsText.length where !covered[idx] {
            let ch = nsText.substring(with: NSRange(location: idx, length: 1))
            if !ch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return nil
            }
        }
        return total > 0 ? total : nil
    }

    // MARK: - 文案格式化

    private static func formatUserMessage(
        statusCode: Int,
        model: String?,
        rawMessage: String,
        isQuotaExhausted: Bool,
        resetDate: Date?,
        remainingSeconds: TimeInterval?,
        now: Date,
        timeZone: TimeZone,
        calendar: Calendar
    ) -> String {
        let recoveryText: String? = {
            guard let resetDate, let remainingSeconds else { return nil }
            let absText = formatResetDate(
                resetDate,
                now: now,
                remainingSeconds: remainingSeconds,
                calendar: calendar,
                timeZone: timeZone
            )
            let relText = formatRemainingDuration(remainingSeconds)
            return "\(absText)（\(relText)）"
        }()

        if isQuotaExhausted {
            let modelLabel = (model?.isEmpty == false) ? model! : "当前模型"
            if let recoveryText {
                return "\(modelLabel) 额度已用尽，\(recoveryText)"
            }
            return "\(modelLabel) 额度已用尽，请稍后再试或切换模型"
        }

        if statusCode == 429 {
            if let recoveryText {
                return "请求过于频繁 (HTTP 429)，\(recoveryText)"
            }
            return rawMessage.isEmpty
                ? "请求过于频繁 (HTTP 429)，请稍后再试"
                : "模型服务错误 (HTTP 429)：\(rawMessage)"
        }

        return rawMessage.isEmpty
            ? "模型服务返回错误 (HTTP \(statusCode))"
            : "模型服务错误 (HTTP \(statusCode))：\(rawMessage)"
    }

    static func formatRemainingDuration(_ seconds: TimeInterval) -> String {
        if seconds < 60 {
            return "约 \(max(1, Int(ceil(seconds)))) 秒后"
        }
        let totalMinutes = max(1, Int((seconds / 60.0).rounded()))
        if totalMinutes < 60 {
            return "约 \(totalMinutes) 分钟后"
        }
        if totalMinutes < 1440 {
            let hours = totalMinutes / 60
            let minutes = totalMinutes % 60
            return minutes > 0 ? "约 \(hours) 小时 \(minutes) 分钟后" : "约 \(hours) 小时后"
        }
        let days = totalMinutes / 1440
        let hours = (totalMinutes % 1440) / 60
        return hours > 0 ? "约 \(days) 天 \(hours) 小时后" : "约 \(days) 天后"
    }

    static func formatResetDate(
        _ resetDate: Date,
        now: Date,
        remainingSeconds: TimeInterval,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> String {
        var cal = calendar
        cal.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = timeZone
        formatter.calendar = cal

        if cal.isDate(resetDate, inSameDayAs: now) {
            formatter.dateFormat = remainingSeconds < 60 ? "HH:mm:ss" : "HH:mm"
            return "预计 \(formatter.string(from: resetDate)) 恢复"
        }
        let startOfToday = cal.startOfDay(for: now)
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday),
           cal.isDate(resetDate, inSameDayAs: tomorrow) {
            formatter.dateFormat = "HH:mm"
            return "预计明天 \(formatter.string(from: resetDate)) 恢复"
        }
        formatter.dateFormat = "M月d日 HH:mm"
        return "预计 \(formatter.string(from: resetDate)) 恢复"
    }

    // MARK: - 基础辅助

    private static func lowercasedHeaders(_ headers: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in headers {
            result[key.lowercased()] = value
        }
        return result
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let str = raw as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 先排除 Bool，防止 Apple Foundation 将 JSON true/false 桥接为 NSNumber(1/0)。
    private static func doubleValue(_ raw: Any?) -> Double? {
        if raw == nil || raw is Bool { return nil }
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let i64 = raw as? Int64 { return Double(i64) }
        if let num = raw as? NSNumber { return num.doubleValue }
        if let str = nonEmptyString(raw) { return Double(str) }
        return nil
    }

    private static func truncatedRawText(from data: Data) -> String {
        let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.count > 160 {
            return String(raw.prefix(160)) + "…"
        }
        return raw
    }
}
