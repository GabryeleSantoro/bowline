import Foundation

// OpenAI-compatible chat completions (OpenRouter, Ollama, LM Studio): request body and SSE decoding.

public struct ToolCall: Equatable, Sendable {
    public var id: String
    public var name: String
    public var arguments: String

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }

    /// The `command` string from `arguments`; nil when the JSON is malformed or the key is missing.
    public var command: String? {
        guard let data = arguments.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["command"] as? String
    }
}

public struct ChatMessage: Equatable, Sendable {
    public enum Role: String, Sendable { case system, user, assistant, tool }
    public var role: Role
    public var content: String?
    public var toolCalls: [ToolCall]
    public var toolCallID: String?

    public init(role: Role, content: String?, toolCalls: [ToolCall] = [], toolCallID: String? = nil) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
    }
}

public enum ChatEvent: Equatable, Sendable {
    case text(String)
    case toolCalls([ToolCall])
}

public enum ChatError: Error, Equatable, Sendable {
    case api(String)
    case http(Int)
    case truncatedStream
}

public enum ChatRequest {
    public static func body(model: String, messages: [ChatMessage], extra: [String: Any] = [:], withTools: Bool = true) -> Data {
        let tool: [String: Any] = [
            "type": "function",
            "function": [
                "name": "run_command",
                "description": "Run one single-line shell command in the user's terminal and return its output.",
                "parameters": [
                    "type": "object",
                    "properties": ["command": ["type": "string", "description": "The command to run."]],
                    "required": ["command"],
                ] as [String: Any],
            ] as [String: Any],
        ]
        let wire: [[String: Any]] = messages.map { m in
            var d: [String: Any] = ["role": m.role.rawValue, "content": m.content as Any? ?? NSNull()]
            if !m.toolCalls.isEmpty {
                d["tool_calls"] = m.toolCalls.map {
                    ["id": $0.id, "type": "function",
                     "function": ["name": $0.name, "arguments": $0.arguments]] as [String: Any]
                }
            }
            if let id = m.toolCallID { d["tool_call_id"] = id }
            return d
        }
        var fixed: [String: Any] = ["model": model, "stream": true, "messages": wire]
        if withTools { fixed["tools"] = [tool] }
        let root = extra.merging(fixed) { _, new in new }
        // Only fails for non-JSON values, which this builder never produces.
        return (try? JSONSerialization.data(withJSONObject: root)) ?? Data()
    }
}

/// Cuts an SSE byte stream into lines at LF only, dropping a CR before it. Foundation's `lines` also cuts at U+2028,
/// U+2029 and U+0085, which some servers (Node, llama.cpp) leave unescaped inside JSON strings.
public struct SSELineSplitter {
    private var line: [UInt8] = []

    public init() {}

    /// The line `byte` completes, if it is an LF.
    public mutating func feed(_ byte: UInt8) -> String? {
        guard byte == 0x0A else {
            line.append(byte)
            return nil
        }
        defer { line.removeAll(keepingCapacity: true) }
        if line.last == 0x0D { line.removeLast() }
        return String(decoding: line, as: UTF8.self)
    }

    /// The last line, if the stream ended without an LF.
    public mutating func finish() -> String? { line.isEmpty ? nil : feed(0x0A) }
}

public struct SSEDecoder {
    private var pending: [Int: ToolCall] = [:]
    /// True once a non-empty finish_reason or [DONE] was seen; a stream ending with false is truncated.
    public private(set) var finished = false

    public init() {}

    public mutating func feed(line: String) throws -> [ChatEvent] {
        guard line.hasPrefix("data:") else { return [] }  // blanks, ":" comments, other SSE fields
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
        if payload == "[DONE]" { return flush() }
        guard let data = payload.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }

        if let err = obj["error"], !(err is NSNull) {
            if let e = err as? [String: Any], let m = e["message"] as? String { throw ChatError.api(m) }
            throw ChatError.api((err as? String) ?? "Provider error")
        }

        var events: [ChatEvent] = []
        for choice in obj["choices"] as? [[String: Any]] ?? [] {
            if let delta = choice["delta"] as? [String: Any] {
                if let text = delta["content"] as? String, !text.isEmpty { events.append(.text(text)) }
                for (pos, frag) in (delta["tool_calls"] as? [[String: Any]] ?? []).enumerated() {
                    absorb(frag, fallbackIndex: pos)
                }
            }
            if let reason = choice["finish_reason"] as? String, !reason.isEmpty { events += flush() }
        }
        return events
    }

    private mutating func absorb(_ frag: [String: Any], fallbackIndex: Int) {
        var index = frag["index"] as? Int ?? fallbackIndex
        // A different non-empty id on an occupied slot is a new call (Ollama sends index 0 or none for every call).
        if let id = frag["id"] as? String, !id.isEmpty,
           let existing = pending[index]?.id, !existing.isEmpty, existing != id {
            index = (pending.keys.max() ?? -1) + 1
        }
        var call = pending[index] ?? ToolCall(id: "", name: "", arguments: "")
        // id and name arrive once (some providers repeat them): keep the first non-empty value.
        if call.id.isEmpty, let id = frag["id"] as? String { call.id = id }
        let fn = frag["function"] as? [String: Any]
        if call.name.isEmpty, let name = fn?["name"] as? String { call.name = name }
        if let args = fn?["arguments"] as? String { call.arguments += args }
        pending[index] = call
    }

    private mutating func flush() -> [ChatEvent] {
        finished = true
        defer { pending = [:] }
        guard !pending.isEmpty else { return [] }
        return [.toolCalls(pending.sorted { $0.key < $1.key }.map(\.value))]
    }
}
