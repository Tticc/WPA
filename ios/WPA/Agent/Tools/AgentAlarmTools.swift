import Foundation

/// 查询 WPA 管理的本机系统闹钟（只读，自动放行）。
struct AgentListAlarmsTool: AgentTool {
    static let toolName = "list_alarms"

    private let backend: any AgentAlarmBackend

    let definition = AgentToolDefinition(
        name: AgentListAlarmsTool.toolName,
        displayName: "查看闹钟",
        description: "查看当前 WPA 创建并管理的本机系统闹钟列表（无法读取系统「时钟」App 中原有的闹钟）。",
        parametersSchema: .object([
            "type": .string("object"),
            "properties": .object([:]),
            "additionalProperties": .bool(false)
        ]),
        effect: .readOnly
    )

    init(backend: any AgentAlarmBackend = SystemAgentAlarmBackend.shared) {
        self.backend = backend
    }

    func execute(arguments: AgentJSONValue, context: AgentExecutionContext) async throws -> AgentToolOutput {
        do {
            let alarms = try await backend.listAlarms()
            let nowText = AgentAlarmTimeFormatting.formatDateTime(Date(), includeSeconds: true)
            if alarms.isEmpty {
                return AgentToolOutput(
                    content: "当前时间：\(nowText)\nWPA 当前没有已设置的系统闹钟（仅显示 WPA 创建的闹钟，不包含系统「时钟」App 中原有的闹钟）。"
                )
            }
            var lines: [String] = ["当前时间：\(nowText)", "WPA 闹钟列表（共 \(alarms.count) 个）："]
            lines.append(contentsOf: alarms.map { $0.formattedLine() })
            return AgentToolOutput(content: lines.joined(separator: "\n"))
        } catch {
            return AgentToolOutput(content: error.localizedDescription, isError: true)
        }
    }
}

/// 创建本机系统闹钟（写操作，首次需用户审批）。
struct AgentSetAlarmTool: AgentTool {
    static let toolName = "set_alarm"

    private let backend: any AgentAlarmBackend

    let definition = AgentToolDefinition(
        name: AgentSetAlarmTool.toolName,
        displayName: "设置闹钟",
        description: "创建本机系统闹钟（iOS 26+ AlarmKit，支持穿透静音与专注模式）。支持相对延时（after_minutes / after_seconds）、指定日期一次性闹钟（date + time 或 hour/minute）以及本地时间单次/每日/每周重复闹钟（time 或 hour/minute + 可选 weekdays）。",
        parametersSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "label": .object([
                    "type": .string("string"),
                    "description": .string("闹钟标题，缺省为「WPA 闹钟」，最多 60 字")
                ]),
                "after_minutes": .object([
                    "type": .string("number"),
                    "description": .string("相对延时分钟数（支持小数，如 0.5 或 10）；不可与定时参数混用")
                ]),
                "after_seconds": .object([
                    "type": .string("integer"),
                    "description": .string("相对延时秒数（非负整数）；可与 after_minutes 累加，不可与定时参数混用")
                ]),
                "time": .object([
                    "type": .string("string"),
                    "description": .string("24 小时制目标时间，格式 HH:mm（如 07:30），与 hour/minute 二选一")
                ]),
                "hour": .object([
                    "type": .string("integer"),
                    "description": .string("目标小时（0-23），与 time 二选一")
                ]),
                "minute": .object([
                    "type": .string("integer"),
                    "description": .string("目标分钟（0-59），配合 hour 使用，缺省为 0")
                ]),
                "date": .object([
                    "type": .string("string"),
                    "description": .string("可选一次性目标日期，格式 YYYY-MM-DD（如 2026-12-20）；不可与 weekdays 混用")
                ]),
                "weekdays": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string")]),
                    "description": .string("可选每周重复的星期列表，支持 monday..sunday、mon..sun、1..7 或 周一..周日；空数组或省略表示不重复")
                ])
            ]),
            "additionalProperties": .bool(false)
        ]),
        effect: .mutating
    )

    init(backend: any AgentAlarmBackend = SystemAgentAlarmBackend.shared) {
        self.backend = backend
    }

    static func approvalPreview(arguments: AgentJSONValue, now: Date = Date()) -> String {
        if let req = try? AgentAlarmRequestParser.parse(arguments, now: now) {
            return req.summaryText()
        }
        return arguments.stringify(prettyPrinted: false)
    }

    func execute(arguments: AgentJSONValue, context: AgentExecutionContext) async throws -> AgentToolOutput {
        do {
            let now = Date()
            let request = try AgentAlarmRequestParser.parse(arguments, now: now)
            let created = try await backend.scheduleAlarm(request, now: now)
            return AgentToolOutput(
                content: "已设置系统闹钟：\n\(created.formattedLine())\n提示：该闹钟由 WPA 管理，如需修改请先取消后再新建。"
            )
        } catch {
            return AgentToolOutput(content: error.localizedDescription, isError: true)
        }
    }
}

/// 取消并删除 WPA 管理的本机系统闹钟（写操作，首次需用户审批）。
struct AgentCancelAlarmTool: AgentTool {
    static let toolName = "cancel_alarm"

    private let backend: any AgentAlarmBackend

    let definition = AgentToolDefinition(
        name: AgentCancelAlarmTool.toolName,
        displayName: "取消闹钟",
        description: "按 alarm_id（UUID）取消并删除 WPA 创建的系统闹钟。调用前如不确定 ID，请先使用 list_alarms 查询。",
        parametersSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "alarm_id": .object([
                    "type": .string("string"),
                    "description": .string("要取消的 WPA 闹钟 UUID，可通过 list_alarms 获取")
                ])
            ]),
            "required": .array([.string("alarm_id")]),
            "additionalProperties": .bool(false)
        ]),
        effect: .mutating
    )

    init(backend: any AgentAlarmBackend = SystemAgentAlarmBackend.shared) {
        self.backend = backend
    }

    static func approvalPreview(arguments: AgentJSONValue) -> String {
        let raw = (arguments["alarm_id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            return arguments.stringify(prettyPrinted: false)
        }
        return "取消闹钟 · ID: \(raw)"
    }

    func execute(arguments: AgentJSONValue, context: AgentExecutionContext) async throws -> AgentToolOutput {
        let raw = (arguments["alarm_id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let uuid = UUID(uuidString: raw) else {
            return AgentToolOutput(
                content: AgentAlarmError.invalidArguments("alarm_id 必须是有效的 UUID 字符串。").localizedDescription,
                isError: true
            )
        }
        do {
            let cancelled = try await backend.cancelAlarm(id: uuid)
            if let cancelled {
                return AgentToolOutput(content: "已取消并删除系统闹钟：\n\(cancelled.formattedLine())")
            }
            return AgentToolOutput(content: "已取消并删除 ID 为 \(uuid.uuidString) 的系统闹钟。")
        } catch {
            return AgentToolOutput(content: error.localizedDescription, isError: true)
        }
    }
}
