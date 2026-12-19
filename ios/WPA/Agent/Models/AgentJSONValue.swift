import Foundation

/// 轻量级任意 JSON 值类型，用于预留 Tool Schema 与参数解析，严格遵循 Sendable。
enum AgentJSONValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case object([String: AgentJSONValue])
    case array([AgentJSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: AgentJSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([AgentJSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "无法解析的 JSON 值类型"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let v):
            try container.encode(v)
        case .int(let v):
            try container.encode(v)
        case .double(let v):
            try container.encode(v)
        case .bool(let v):
            try container.encode(v)
        case .object(let v):
            try container.encode(v)
        case .array(let v):
            try container.encode(v)
        case .null:
            try container.encodeNil()
        }
    }

    func toFoundationObject() -> Any {
        switch self {
        case .string(let v):
            return v
        case .int(let v):
            return v
        case .double(let v):
            return v
        case .bool(let v):
            return v
        case .object(let dict):
            return dict.mapValues { $0.toFoundationObject() }
        case .array(let items):
            return items.map { $0.toFoundationObject() }
        case .null:
            return NSNull()
        }
    }

    static func parse(jsonString: String) -> AgentJSONValue {
        let trimmed = jsonString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(AgentJSONValue.self, from: data) else {
            return .object([:])
        }
        return decoded
    }

    func stringify(prettyPrinted: Bool = false) -> String {
        let obj = toFoundationObject()
        guard JSONSerialization.isValidJSONObject(obj) else {
            switch self {
            case .string(let s): return s
            case .int(let i): return String(i)
            case .double(let d): return String(d)
            case .bool(let b): return b ? "true" : "false"
            case .null: return "null"
            case .object, .array: return "{}"
            }
        }
        let options: JSONSerialization.WritingOptions = prettyPrinted ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: options),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    subscript(key: String) -> AgentJSONValue? {
        guard case .object(let dict) = self else { return nil }
        return dict[key]
    }

    var stringValue: String? {
        guard case .string(let v) = self else { return nil }
        return v
    }

    var intValue: Int? {
        guard case .int(let v) = self else { return nil }
        return v
    }

    var doubleValue: Double? {
        switch self {
        case .double(let v):
            return v
        case .int(let v):
            return Double(v)
        default:
            return nil
        }
    }

    var arrayValue: [AgentJSONValue]? {
        guard case .array(let v) = self else { return nil }
        return v
    }

    var boolValue: Bool? {
        guard case .bool(let v) = self else { return nil }
        return v
    }
}
