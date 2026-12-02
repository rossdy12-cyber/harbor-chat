import Foundation

// MARK: - wire types (must match bridge.py)

struct ChatThread: Identifiable, Decodable, Hashable {
    let id: String
    let events: Int
    let lastAt: String?
    let title: String
    let preview: String?
    let lastRole: String?
    /// which machine this thread lives on ("Desktop", "Aether", …)
    let sourceName: String?
}

struct ChatEvent: Identifiable, Decodable, Hashable {
    let seq: Int
    let type: String
    let at: String
    let payload: JSONValue

    var id: Int { seq }

    var body: String {
        for key in ["text", "message", "summary", "title", "status", "kind"] {
            if let value = payload[key]?.stringValue, !value.isEmpty { return value }
        }
        return ""
    }

    var role: String? { payload["role"]?.stringValue }
    var streaming: Bool { payload["streaming"]?.boolValue ?? false }
    var detail: String? {
        let skip: Set<String> = ["text", "message", "summary", "title", "role", "streaming"]
        let rest = payload.dictionaryValue.filter { !skip.contains($0.key) && !$0.value.isNull }
        guard !rest.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(JSONValue.dictionary(rest)),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return nil
    }

    /// what the UI colours by
    var kind: String {
        let t = type.lowercased()
        if role == "user" { return "user" }
        if t.contains("error") || t.contains("fail") || payload["error"] != nil { return "error" }
        if t.contains("tool") || t.contains("command") || t.contains("bash") { return "tool" }
        return "assistant"
    }
}

// MARK: - tiny dynamic JSON so unknown payload fields can't break decoding

enum JSONValue: Codable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .null }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v):   try c.encode(v)
        case .object(let v): try c.encode(v)
        case .array(let v):  try c.encode(v)
        case .null:          try c.encodeNil()
        }
    }

    static func dictionary(_ d: [String: JSONValue]) -> JSONValue { .object(d) }

    var stringValue: String? { if case .string(let v) = self { return v }; return nil }
    var boolValue: Bool? { if case .bool(let v) = self { return v }; return nil }
    var isNull: Bool { if case .null = self { return true }; return false }
    var dictionaryValue: [String: JSONValue] { if case .object(let v) = self { return v }; return [:] }

    subscript(key: String) -> JSONValue? { dictionaryValue[key] }
}

// MARK: - transport

struct ThreadsResponse: Decodable {
    let threads: [ChatThread]
}

struct EventsResponse: Decodable {
    let thread: String
    let events: [ChatEvent]
}

struct SendResult: Decodable {
    let ok: Bool?
    let errors: [String]?
}
