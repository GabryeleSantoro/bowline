import BowlineCore
import Foundation

/// Streams chat completions from the configured OpenAI-compatible endpoint.
struct URLSessionChatClient: ChatClient {
    let settings: AISettings
    /// false = plain chat: the request carries no tool definitions.
    let withTools: Bool

    init(settings: AISettings, withTools: Bool = true) {
        self.settings = settings
        self.withTools = withTools
    }

    func stream(messages: [ChatMessage]) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await URLSession.shared.bytes(for: request(messages), delegate: NoRedirects())
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(code) else { throw await Self.failure(code, bytes) }
                    var decoder = SSEDecoder(), splitter = SSELineSplitter()
                    func deliver(_ line: String?) throws {
                        for event in try line.map({ try decoder.feed(line: $0) }) ?? [] { continuation.yield(event) }
                    }
                    for try await byte in bytes { try deliver(splitter.feed(byte)) }
                    try deliver(splitter.finish())
                    guard decoder.finished else { throw ChatError.truncatedStream }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func request(_ messages: [ChatMessage]) throws -> URLRequest {
        let url: URL
        do {
            url = try settings.endpoint()
        } catch ConfigError.invalid(field: "model") {
            throw ChatError.api("No model is set in the AI settings")
        } catch {
            throw ChatError.api("The base URL in the AI settings is invalid (plain http is allowed only for localhost)")
        }
        // Idle time allowed between bytes: a local model can take a long while to load before its first token.
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let key = settings.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        if settings.preset == .openRouter { request.setValue("Bowline", forHTTPHeaderField: "X-Title") }
        request.httpBody = ChatRequest.body(model: settings.model.trimmingCharacters(in: .whitespaces), messages: messages, extra: settings.extraBody(), withTools: withTools)
        return request
    }

    /// The provider's own message when the body has one, else the status. 401, 403 and 429 always keep the status:
    /// AgentLoop explains those better, and an auth error body can echo part of the key.
    private static func failure(_ code: Int, _ bytes: URLSession.AsyncBytes) async -> ChatError {
        guard ![401, 403, 429].contains(code) else { return .http(code) }
        let body = (try? await bytes.prefix(2048).reduce(into: Data()) { $0.append($1) }) ?? Data()
        let error = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any])?["error"]
        guard let message = (error as? [String: Any])?["message"] as? String ?? error as? String,
              !message.isEmpty else { return .http(code) }
        return .api(message)
    }
}

/// Refuses redirects: a 307 or 308 resends the conversation, terminal output included, to wherever it points, plain
/// http too. (URLSession already drops the Authorization header on a redirect.)
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
