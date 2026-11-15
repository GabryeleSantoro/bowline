import Foundation

public enum AIMode: String, Codable, CaseIterable, Sendable { case ask, safe, full }

public enum AIPreset: String, Codable, CaseIterable, Sendable {
    case openRouter, ollama, lmStudio, custom

    public var baseURL: String {
        switch self {
        case .openRouter: "https://openrouter.ai/api/v1"
        case .ollama: "http://localhost:11434/v1"
        case .lmStudio: "http://localhost:1234/v1"
        case .custom: ""
        }
    }

    /// Custom endpoints may or may not need a key, so it is optional there.
    public var needsKey: Bool { self == .openRouter }
}

/// OpenAI-compatible provider settings. Lives in the sealed vault document, so the API key is encrypted at rest.
public struct AISettings: Codable, Equatable, Sendable {
    public var preset: AIPreset
    public var baseURL: String
    public var model: String
    public var apiKey: String?
    public var defaultMode: AIMode

    public init(preset: AIPreset = .openRouter, baseURL: String? = nil, model: String = "",
                apiKey: String? = nil, defaultMode: AIMode = .ask) {
        self.preset = preset
        self.baseURL = baseURL ?? preset.baseURL
        self.model = model
        self.apiKey = apiKey
        self.defaultMode = defaultMode
    }

    /// Whether a chat started with `other` would talk to the same provider: everything counts but the default mode.
    public func sameProvider(as other: AISettings) -> Bool {
        var other = other
        other.defaultMode = defaultMode
        return other == self
    }

    /// `<baseURL>/chat/completions`. Plain `http` is only accepted for loopback, so a key never crosses the network in clear.
    public func endpoint() throws -> URL {
        guard !model.trimmingCharacters(in: .whitespaces).isEmpty else { throw ConfigError.invalid(field: "model") }
        var base = baseURL.trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/chat/completions"), let host = url.host(percentEncoded: false),
              let scheme = url.scheme?.lowercased() else { throw ConfigError.invalid(field: "baseURL") }
        switch scheme {
        case "https": break
        case "http" where ["localhost", "127.0.0.1", "::1"].contains(host.lowercased()): break
        default: throw ConfigError.invalid(field: "baseURL")
        }
        return url
    }
}
