import Foundation

private func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    if actual != expected {
        fatalError("Line \(line): \(message)\n  actual:   \(actual)\n  expected: \(expected)")
    }
}

private func assertTrue(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition {
        fatalError("Line \(line): \(message)")
    }
}

private func jsonData(_ object: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}

private let tz = TimeZone(secondsFromGMT: 8 * 3600)!
private var cal = Calendar(identifier: .gregorian)
cal.timeZone = tz

// 2026-12-19 17:43:09 +0800（距 18:49:29 正好 3980 秒）
private let resetEpoch: TimeInterval = 1_797_677_369
private let now = Date(timeIntervalSince1970: resetEpoch - 3980)

// 1. 真实 CPA model_cooldown 响应（HTTP 429 + Retry-After: 3980）
do {
    let body = jsonData([
        "error": [
            "code": "model_cooldown",
            "last_upstream_error": "usage_limit_reached: The usage limit has been reached",
            "message": "All credentials for model gpt-6.3-astra are cooling down via provider codex (last error: usage_limit_reached: The usage limit has been reached)",
            "model": "gpt-6.3-astra",
            "provider": "codex",
            "reset_seconds": 3980,
            "reset_time": "1h6m20s"
        ]
    ])
    let failure = AgentLLMErrorParser.parse(
        statusCode: 429,
        headers: ["Retry-After": "3980"],
        data: body,
        requestedModel: "fallback-ignored",
        now: now,
        timeZone: tz,
        calendar: cal
    )
    assertTrue(failure.isQuotaExhausted, "CPA model_cooldown should be quota exhausted")
    assertTrue(!failure.shouldRetry, "CPA model_cooldown must not retry")
    assertTrue(failure.retryDelaySeconds == nil, "Non-retryable failure should have nil retryDelaySeconds")
    assertEqual(failure.model, "gpt-6.3-astra", "Prefer error.model over requestedModel")
    assertEqual(
        failure.userMessage,
        "gpt-6.3-astra 额度已用尽，预计 18:49 恢复（约 1 小时 6 分钟后）",
        "CPA model_cooldown userMessage mismatch"
    )
}

// 2. 真实 Codex 原生 usage_limit_reached 响应（优先使用 resets_at 绝对时间戳）
do {
    let codexNow = Date(timeIntervalSince1970: resetEpoch - 4794)
    let body = jsonData([
        "error": [
            "type": "usage_limit_reached",
            "message": "The usage limit has been reached",
            "plan_type": "plus",
            "resets_at": 1_797_677_369,
            "limit_window_minutes": 300,
            "resets_in_seconds": 4000
        ]
    ])
    let failure = AgentLLMErrorParser.parse(
        statusCode: 429,
        headers: [:],
        data: body,
        requestedModel: "gpt-6.3-astra",
        now: codexNow,
        timeZone: tz,
        calendar: cal
    )
    assertTrue(failure.isQuotaExhausted, "Codex usage_limit_reached should be quota exhausted")
    assertTrue(!failure.shouldRetry, "Codex usage_limit_reached must not retry")
    assertEqual(failure.model, "gpt-6.3-astra", "Fallback to requestedModel when error.model missing")
    assertEqual(failure.remainingSeconds, 4794, "Should prefer resets_at over resets_in_seconds")
    assertEqual(
        failure.userMessage,
        "gpt-6.3-astra 额度已用尽，预计 18:49 恢复（约 1 小时 20 分钟后）",
        "Codex usage_limit_reached userMessage mismatch"
    )
}

// 3. 毫秒级时间戳与 ISO-8601 字符串
do {
    let msBody = jsonData([
        "error": [
            "code": "insufficient_quota",
            "resets_at": Int64((resetEpoch) * 1000)
        ]
    ])
    let msFailure = AgentLLMErrorParser.parse(
        statusCode: 429,
        headers: [:],
        data: msBody,
        requestedModel: "gpt-4o",
        now: now,
        timeZone: tz,
        calendar: cal
    )
    assertEqual(msFailure.remainingSeconds, 3980, "Millisecond resets_at should convert to seconds")

    let isoBody = jsonData([
        "error": [
            "code": "quota_exceeded",
            "resets_at": "2026-12-19T10:49:29Z"
        ]
    ])
    let isoFailure = AgentLLMErrorParser.parse(
        statusCode: 429,
        headers: [:],
        data: isoBody,
        requestedModel: "gpt-4o",
        now: now,
        timeZone: tz,
        calendar: cal
    )
    assertEqual(isoFailure.remainingSeconds, 3980, "ISO-8601 resets_at should parse accurately")
}

// 4. OpenAI insufficient_quota（无恢复时间）
do {
    let body = jsonData([
        "error": [
            "type": "insufficient_quota",
            "code": "insufficient_quota",
            "message": "You exceeded your current quota."
        ]
    ])
    let failure = AgentLLMErrorParser.parse(
        statusCode: 429,
        headers: [:],
        data: body,
        requestedModel: "gpt-4o",
        now: now,
        timeZone: tz,
        calendar: cal
    )
    assertTrue(failure.isQuotaExhausted, "insufficient_quota should be quota exhausted")
    assertTrue(!failure.shouldRetry, "insufficient_quota must not retry")
    assertEqual(
        failure.userMessage,
        "gpt-4o 额度已用尽，请稍后再试或切换模型",
        "Fallback message when no recovery time"
    )
}

// 5. 跨天 & 多档时长格式化
do {
    // 5a. 不足 1 分钟：HH:mm:ss + 约 45 秒后
    let secBody = jsonData(["error": ["code": "usage_limit_reached", "reset_seconds": 45]])
    let secFailure = AgentLLMErrorParser.parse(
        statusCode: 429, headers: [:], data: secBody, requestedModel: "m", now: now, timeZone: tz, calendar: cal
    )
    assertEqual(secFailure.userMessage, "m 额度已用尽，预计 17:43:54 恢复（约 45 秒后）", "Sub-minute format mismatch")

    // 5b. 59m50s 边界：进位为约 1 小时后，不出现约 60 分钟后
    assertEqual(AgentLLMErrorParser.formatRemainingDuration(3590), "约 1 小时后", "59m50s should round to 1 hour")
    assertEqual(AgentLLMErrorParser.formatRemainingDuration(86_390), "约 1 天后", "23h59m50s should round to 1 day")

    // 5c. 明天：17:43:09 -> 次日 08:30:00（14 小时 46 分 51 秒）
    let tomorrowComps = DateComponents(calendar: cal, timeZone: tz, year: 2026, month: 12, day: 20, hour: 8, minute: 30, second: 0)
    let tomorrowDate = cal.date(from: tomorrowComps)!
    let tomorrowBody = jsonData(["error": ["code": "usage_limit_reached", "resets_at": tomorrowDate.timeIntervalSince1970]])
    let tomorrowFailure = AgentLLMErrorParser.parse(
        statusCode: 429, headers: [:], data: tomorrowBody, requestedModel: "gpt-6.3-astra", now: now, timeZone: tz, calendar: cal
    )
    assertEqual(
        tomorrowFailure.userMessage,
        "gpt-6.3-astra 额度已用尽，预计明天 08:30 恢复（约 14 小时 47 分钟后）",
        "Tomorrow format mismatch"
    )

    // 5d. 后天：12月21日 09:00
    let laterComps = DateComponents(calendar: cal, timeZone: tz, year: 2026, month: 12, day: 21, hour: 9, minute: 0, second: 0)
    let laterDate = cal.date(from: laterComps)!
    let laterBody = jsonData(["error": ["code": "usage_limit_reached", "resets_at": laterDate.timeIntervalSince1970]])
    let laterFailure = AgentLLMErrorParser.parse(
        statusCode: 429, headers: [:], data: laterBody, requestedModel: "gpt-6.3-astra", now: now, timeZone: tz, calendar: cal
    )
    assertEqual(
        laterFailure.userMessage,
        "gpt-6.3-astra 额度已用尽，预计 12月21日 09:00 恢复（约 1 天 15 小时后）",
        "Multi-day format mismatch"
    )
}

// 6. HTTP-Date Retry-After 与 x-ratelimit-reset-requests（ms 优先于 m）
do {
    let httpDateFailure = AgentLLMErrorParser.parse(
        statusCode: 429,
        headers: ["retry-after": "Sat, 19 Dec 2026 10:49:29 GMT"],
        data: jsonData(["error": ["message": "Rate limited"]]),
        requestedModel: "gpt-6.3-astra",
        now: now,
        timeZone: tz,
        calendar: cal
    )
    assertTrue(!httpDateFailure.isQuotaExhausted, "Plain rate limit should not be quota exhausted")
    assertTrue(!httpDateFailure.shouldRetry, "Long HTTP-Date Retry-After (>60s) should not auto retry")
    assertEqual(
        httpDateFailure.userMessage,
        "请求过于频繁 (HTTP 429)，预计 18:49 恢复（约 1 小时 6 分钟后）",
        "HTTP-Date Retry-After message mismatch"
    )

    assertEqual(AgentLLMErrorParser.parseDurationString("500ms"), 0.5, "500ms must not parse as 500 minutes")
    assertEqual(AgentLLMErrorParser.parseDurationString("1h6m20s"), 3980, "1h6m20s mismatch")
    assertTrue(AgentLLMErrorParser.parseDurationString("reset in 5m") == nil, "Noise text must not parse as duration")

    let msHeaderFailure = AgentLLMErrorParser.parse(
        statusCode: 429,
        headers: ["x-ratelimit-reset-requests": "500ms"],
        data: jsonData(["error": ["message": "Rate limit reached"]]),
        requestedModel: "gpt-4o",
        now: now,
        timeZone: tz,
        calendar: cal
    )
    assertEqual(msHeaderFailure.remainingSeconds, 0.5, "500ms header should remain 0.5s")
    assertTrue(msHeaderFailure.shouldRetry, "Short 500ms rate limit should stay retryable")
    assertEqual(msHeaderFailure.retryDelaySeconds, 1.0, "Retry delay should clamp up to 1.0s")
}

// 7. 短时普通限流 429（仍可重试）与长冷却非额度 429（停止重试）
do {
    let shortRL = AgentLLMErrorParser.parse(
        statusCode: 429,
        headers: ["Retry-After": "5"],
        data: jsonData(["error": ["message": "Rate limit reached"]]),
        requestedModel: "gpt-4o",
        now: now,
        timeZone: tz,
        calendar: cal
    )
    assertTrue(!shortRL.isQuotaExhausted, "Short 429 is not quota exhausted")
    assertTrue(shortRL.shouldRetry, "Short 429 should remain retryable")
    assertEqual(shortRL.retryDelaySeconds, 5.0, "Short 429 retryDelaySeconds mismatch")

    let longRL = AgentLLMErrorParser.parse(
        statusCode: 429,
        headers: ["Retry-After": "120"],
        data: jsonData(["error": ["message": "Too many requests"]]),
        requestedModel: "gpt-4o",
        now: now,
        timeZone: tz,
        calendar: cal
    )
    assertTrue(!longRL.isQuotaExhausted, "Long non-quota 429 is not quota exhausted")
    assertTrue(!longRL.shouldRetry, "Long non-quota 429 (>60s) must not auto retry")
    assertEqual(
        longRL.userMessage,
        "请求过于频繁 (HTTP 429)，预计 17:45 恢复（约 2 分钟后）",
        "Long non-quota 429 message mismatch"
    )
}

// 8. 普通非 429 错误（401 / 503）与 SSE 200 内嵌额度错误
do {
    let authErr = AgentLLMErrorParser.parse(
        statusCode: 401,
        headers: [:],
        data: jsonData(["error": ["message": "Invalid API key"]]),
        requestedModel: "gpt-4o",
        now: now,
        timeZone: tz,
        calendar: cal
    )
    assertTrue(!authErr.shouldRetry, "401 must not retry")
    assertEqual(authErr.userMessage, "模型服务错误 (HTTP 401)：Invalid API key", "401 message mismatch")

    let srvErr = AgentLLMErrorParser.parse(
        statusCode: 503,
        headers: [:],
        data: jsonData(["error": ["message": "Service unavailable"]]),
        requestedModel: "gpt-4o",
        now: now,
        timeZone: tz,
        calendar: cal
    )
    assertTrue(srvErr.shouldRetry, "503 should remain retryable")
    assertEqual(srvErr.userMessage, "模型服务错误 (HTTP 503)：Service unavailable", "503 message mismatch")

    let sseQuota = AgentLLMErrorParser.parseEmbeddedError(
        statusCode: 200,
        errorObject: [
            "type": "usage_limit_reached",
            "message": "The usage limit has been reached",
            "resets_at": 1_797_677_369
        ],
        requestedModel: "gpt-6.3-astra",
        now: now,
        timeZone: tz,
        calendar: cal
    )
    assertTrue(sseQuota.isQuotaExhausted, "SSE embedded quota error should be detected")
    assertTrue(!sseQuota.shouldRetry, "SSE embedded error must not retry")
    assertEqual(
        sseQuota.userMessage,
        "gpt-6.3-astra 额度已用尽，预计 18:49 恢复（约 1 小时 6 分钟后）",
        "SSE embedded quota message mismatch"
    )
}

// 9. 异常边界：Bool JSON 值、负数、超 30 天重置时间、非 JSON 超长原文截断
do {
    let boolBody = jsonData([
        "error": [
            "code": "insufficient_quota",
            "resets_at": true,
            "reset_seconds": true,
            "retry_after": false
        ]
    ])
    let boolFailure = AgentLLMErrorParser.parse(
        statusCode: 429, headers: [:], data: boolBody, requestedModel: "m", now: now, timeZone: tz, calendar: cal
    )
    assertTrue(boolFailure.resetDate == nil, "Bool values must not parse as timestamps or seconds")

    let badRangeBody = jsonData([
        "error": [
            "code": "usage_limit_reached",
            "reset_seconds": -10,
            "resets_in_seconds": 31 * 24 * 3600
        ]
    ])
    let badRangeFailure = AgentLLMErrorParser.parse(
        statusCode: 429, headers: [:], data: badRangeBody, requestedModel: "m", now: now, timeZone: tz, calendar: cal
    )
    assertTrue(badRangeFailure.resetDate == nil, "Negative or >30d reset values must be ignored")

    let longRaw = String(repeating: "x", count: 200)
    let rawFailure = AgentLLMErrorParser.parse(
        statusCode: 500,
        headers: [:],
        data: Data(longRaw.utf8),
        requestedModel: "m",
        now: now,
        timeZone: tz,
        calendar: cal
    )
    assertEqual(rawFailure.rawMessage.count, 161, "Raw fallback should truncate to 160 chars plus ellipsis")
}

print("agent_llm_error_tests: PASS")
