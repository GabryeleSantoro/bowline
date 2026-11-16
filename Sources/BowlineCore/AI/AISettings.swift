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

public enum ReasoningEffort: String, Codable, CaseIterable, Sendable { case low, medium, high }

/// OpenRouter's `provider.sort`: how it ranks the providers serving a model.
public enum ProviderSort: String, Codable, CaseIterable, Sendable { case price, throughput, latency }

/// OpenAI-compatible provider settings. Lives in the sealed vault document, so the API key is encrypted at rest.
public struct AISettings: Codable, Equatable, Sendable {
    public var preset: AIPreset
    public var baseURL: String
    public var model: String
    public var apiKey: String?
    public var defaultMode: AIMode
    // Optional tuning, nil = the provider's default. Optionals so vaults saved before these existed still decode.
    public var reasoningEffort: ReasoningEffort?
    public var temperature: Double?
    public var maxTokens: Int?
    /// OpenRouter only: comma-separated provider names tried in order, e.g. "anthropic, openai".
    public var providerOrder: String?
    public var providerSort: ProviderSort?
    /// OpenRouter only: only route to providers that don't store or train on prompts. Terminal output is sensitive.
    public var denyDataCollection: Bool?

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

    /// `self`, about to replace `old`: a key carried over unchanged to another preset or host is dropped, so it never
    /// reaches a server it wasn't entered for. A key typed in the same change is kept.
    public func droppingKey(movedFrom old: AISettings) -> AISettings {
        var s = self
        if apiKey == old.apiKey, preset != old.preset || Self.host(baseURL) != Self.host(old.baseURL) { s.apiKey = nil }
        return s
    }

    /// Extra top-level fields for the chat request, from the tuning settings. Out-of-range values are clamped, and the
    /// OpenRouter-only ones are never sent to other hosts.
    public func extraBody() -> [String: Any] {
        var b: [String: Any] = [:]
        if let e = reasoningEffort { b[preset == .openRouter ? "reasoning" : "reasoning_effort"] = preset == .openRouter ? ["effort": e.rawValue] : e.rawValue }
        if let t = temperature { b["temperature"] = min(max(t, 0), 2) }
        if let m = maxTokens, m > 0 { b["max_tokens"] = m }
        guard preset == .openRouter else { return b }
        var provider: [String: Any] = [:]
        let order = (providerOrder ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if !order.isEmpty { provider["order"] = order }
        if let s = providerSort { provider["sort"] = s.rawValue }
        if denyDataCollection == true { provider["data_collection"] = "deny" }
        if !provider.isEmpty { b["provider"] = provider }
        return b
    }

    /// Lowercased; nil while the URL doesn't parse (e.g. half typed).
    public static func host(_ baseURL: String) -> String? {
        URL(string: baseURL.trimmingCharacters(in: .whitespaces))?.host(percentEncoded: false)?.lowercased()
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
