import Foundation
import Testing
@testable import BowlineCore

@Test func decodesVaultWithoutAI() throws {
    let json = #"{"version":1,"groups":[],"hosts":[],"keys":[],"identities":[]}"#
    let v = try JSONDecoder().decode(VaultData.self, from: Data(json.utf8))
    #expect(v.ai == nil)
}

@Test func roundTripsAISettings() throws {
    var v = VaultData()
    v.ai = AISettings(preset: .ollama, model: "llama3", apiKey: "k", defaultMode: .safe)
    #expect(v.ai?.baseURL == "http://localhost:11434/v1")
    #expect(try JSONDecoder().decode(VaultData.self, from: JSONEncoder().encode(v)) == v)
}

@Test(arguments: ["https://openrouter.ai/api/v1/", "https://openrouter.ai/api/v1"])
func endpointAppendsChatCompletions(base: String) throws {
    let s = AISettings(baseURL: base, model: "m")
    #expect(try s.endpoint().absoluteString == "https://openrouter.ai/api/v1/chat/completions")
}

@Test(arguments: ["http://localhost:11434/v1", "http://127.0.0.1:1/v1", "http://[::1]:1/v1"])
func allowsHTTPOnlyForLoopback(base: String) throws {
    _ = try AISettings(baseURL: base, model: "m").endpoint()
}

@Test(arguments: ["http://example.com/v1", "http://192.168.1.5/v1"])
func rejectsHTTPElsewhere(base: String) {
    #expect(throws: ConfigError.self) { try AISettings(baseURL: base, model: "m").endpoint() }
}

@Test func rejectsEmptyModel() {
    #expect(throws: ConfigError.self) { try AISettings().endpoint() }
}

@Test func presetDefaults() {
    #expect(AIPreset.lmStudio.baseURL == "http://localhost:1234/v1")
    #expect(AIPreset.allCases.filter(\.needsKey) == [.openRouter])
}

@Test func sameProviderIgnoresOnlyTheDefaultMode() {
    let s = AISettings(preset: .openRouter, model: "m", apiKey: "k")
    var mode = s, key = s, model = s, url = s
    mode.defaultMode = .safe
    key.apiKey = "k2"
    model.model = "m2"
    url.baseURL = "http://localhost:11434/v1"
    #expect(s.sameProvider(as: mode))
    #expect(!s.sameProvider(as: key) && !s.sameProvider(as: model) && !s.sameProvider(as: url))
}

@Test func keyIsDroppedWhenItWouldReachAnotherProvider() {
    let old = AISettings(preset: .openRouter, model: "m", apiKey: "k")
    var preset = old, host = old, path = old, typed = old, mode = old
    preset.preset = .custom
    host.baseURL = "https://API.example.com/v1"
    path.baseURL = "https://OpenRouter.ai/other/v1"
    typed.baseURL = "https://api.example.com/v1"
    typed.apiKey = "k2"
    mode.defaultMode = .full
    #expect(preset.droppingKey(movedFrom: old).apiKey == nil)
    #expect(host.droppingKey(movedFrom: old).apiKey == nil)
    #expect(path.droppingKey(movedFrom: old).apiKey == "k")
    #expect(typed.droppingKey(movedFrom: old).apiKey == "k2")
    #expect(mode.droppingKey(movedFrom: old) == mode)
}

@Test func extraBodyMapsTuningPerProvider() throws {
    var s = AISettings(preset: .openRouter, model: "m")
    #expect(s.extraBody().isEmpty)
    s.reasoningEffort = .high; s.temperature = 9; s.maxTokens = 100
    s.providerOrder = " anthropic, ,openai "; s.providerSort = .latency; s.denyDataCollection = true
    let b = s.extraBody()
    #expect((b["reasoning"] as? [String: String]) == ["effort": "high"])
    #expect(b["temperature"] as? Double == 2 && b["max_tokens"] as? Int == 100)
    let p = try #require(b["provider"] as? [String: Any])
    #expect(p["order"] as? [String] == ["anthropic", "openai"] && p["sort"] as? String == "latency" && p["data_collection"] as? String == "deny")
    s.preset = .ollama
    #expect(s.extraBody()["provider"] == nil && s.extraBody()["reasoning_effort"] as? String == "high")
}
