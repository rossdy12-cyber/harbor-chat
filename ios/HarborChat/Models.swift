import Foundation

struct PendingAttachment: Identifiable, Equatable {
    let id: String
    let name: String
    let mimeType: String
    let data: Data

    init(id: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(16).description,
         name: String,
         mimeType: String,
         data: Data) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.data = data
    }

    var isImage: Bool {
        mimeType.lowercased().hasPrefix("image/")
    }

    var sizeLabel: String {
        let kb = Double(data.count) / 1024.0
        if kb >= 1024.0 {
            return String(format: "%.1f MB", kb / 1024.0)
        }
        return String(format: "%.1f KB", max(kb, 0.1))
    }
}

struct HarborAttachmentMeta: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let mimeType: String
    let sizeLabel: String?

    var isImage: Bool {
        mimeType.lowercased().hasPrefix("image/")
    }
}

enum EngineFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case antigravity = "Antigravity"
    case deepai = "DeepAI"
    var id: String { rawValue }
}

struct ChatThread: Identifiable, Decodable, Hashable {
    let id: String
    let engine: String?
    let events: Int
    let lastAt: String?
    let title: String
    let preview: String?
    let lastRole: String?
    let sourceName: String?

    var isAntigravity: Bool {
        if let e = engine?.lowercased(), e.contains("antigravity") || e == "agy" {
            return true
        }
        return id.contains("agy:")
    }

    var engineBadge: String {
        isAntigravity ? "ANTIGRAVITY" : "DEEPAI"
    }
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
    var thinking: String? {
        guard let t = payload["thinking"]?.stringValue, !t.isEmpty else { return nil }
        return t
    }
    var toolsList: [String] {
        guard case .array(let items)? = payload["tools"] else { return [] }
        return items.compactMap { $0.stringValue }
    }

    var attachments: [HarborAttachmentMeta] {
        guard case .array(let items)? = payload["harborAttachments"] else { return [] }
        return items.compactMap { item in
            let d = item.dictionaryValue
            guard let id = d["id"]?.stringValue, !id.isEmpty else { return nil }
            let name = d["name"]?.stringValue ?? "attachment"
            let mime = d["mimeType"]?.stringValue ?? "application/octet-stream"
            let size = d["sizeLabel"]?.stringValue
            return HarborAttachmentMeta(id: id, name: name, mimeType: mime, sizeLabel: size)
        }
    }

    var detail: String? {
        let skip: Set<String> = ["text", "message", "summary", "title", "role", "streaming", "thinking", "tools", "harborAttachments"]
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

    var kind: String {
        let t = type.lowercased()
        if role == "user" { return "user" }
        if t.contains("error") || t.contains("fail") || payload["error"] != nil { return "error" }
        if t.contains("tool") || t.contains("command") || t.contains("bash") { return "tool" }
        return "assistant"
    }
}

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

struct PingResponse: Decodable {
    let ok: Bool?
    let authRequired: Bool?
    let setupRequired: Bool?
    let authenticated: Bool?
    let username: String?
    let desktopOnline: Bool?
}

struct AuthResult: Decodable {
    let ok: Bool?
    let token: String?
    let username: String?
    let error: String?
    let setupRequired: Bool?
}

struct ThreadsResponse: Decodable {
    let threads: [ChatThread]
    let desktopOnline: Bool?
}

struct EventsResponse: Decodable {
    let thread: String
    let events: [ChatEvent]
}

struct SendResult: Decodable {
    let ok: Bool?
    let threadId: String?
    let errors: [String]?
    let error: String?
    let message: String?
}

struct PushStatusResponse: Decodable {
    let ok: Bool?
    let apnsKeyReady: Bool?
    let teamId: String?
    let keyId: String?
    let profileInstalled: Bool?
    let apsEnvironment: String?
    let profileExpiresAt: String?
    let registeredDevices: Int?
}
