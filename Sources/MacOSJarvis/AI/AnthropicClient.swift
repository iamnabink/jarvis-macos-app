import Foundation

/// Minimal Anthropic Messages API client over URLSession.
///
/// Swift has no official Anthropic SDK, so this speaks the documented REST shape
/// directly: POST /v1/messages with the `x-api-key` and `anthropic-version` headers.
actor AnthropicClient {

    enum Model {
        /// The voice path. Latency matters more than depth for one-sentence replies.
        static let fast = "claude-haiku-4-5"
        /// Research, planning and screen vision.
        static let deep = "claude-opus-5"
    }

    struct Message: Codable {
        let role: String       // "user" | "assistant"
        let content: String

        static func user(_ text: String) -> Message { .init(role: "user", content: text) }
        static func assistant(_ text: String) -> Message { .init(role: "assistant", content: text) }
    }

    enum ClientError: LocalizedError {
        case missingKey
        case http(status: Int, body: String)
        case malformedResponse
        case refused(category: String?, explanation: String?)

        var errorDescription: String? {
            switch self {
            case .missingKey:
                return "No Anthropic API key is set. Add one in Settings."
            case .http(let status, let body):
                return "Anthropic API returned \(status): \(body.prefix(300))"
            case .malformedResponse:
                return "The Anthropic API returned a response in an unexpected shape."
            case .refused(let category, let explanation):
                return "The model declined this request\(category.map { " (\($0))" } ?? ""). \(explanation ?? "")"
            }
        }
    }

    private let session: URLSession
    private let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 300
        session = URLSession(configuration: config)
    }

    /// One completion. Returns the concatenated text blocks.
    func complete(
        system: String,
        messages: [Message],
        model: String = Model.fast,
        maxTokens: Int = 1024,
        imageBase64: String? = nil
    ) async throws -> String {
        let key = await MainActor.run { Config.shared.anthropicKey }
        guard !key.isEmpty else { throw ClientError.missingKey }

        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": system,
            "messages": Self.encode(messages, attachingImage: imageBase64),
        ]
        // Haiku predates adaptive thinking; only the Opus path gets it.
        if model == Model.deep {
            body["thinking"] = ["type": "adaptive"]
            body["output_config"] = ["effort": "medium"]
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClientError.malformedResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw ClientError.http(status: http.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClientError.malformedResponse
        }

        // A refusal comes back as HTTP 200 — check before reading content.
        if json["stop_reason"] as? String == "refusal" {
            let details = json["stop_details"] as? [String: Any]
            throw ClientError.refused(
                category: details?["category"] as? String,
                explanation: details?["explanation"] as? String
            )
        }

        guard let blocks = json["content"] as? [[String: Any]] else { throw ClientError.malformedResponse }
        let text = blocks
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()

        await UsageLog.shared.record(response: json, model: model)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cheap credential probe for the Settings panel.
    func testConnection() async -> ConnectionTest {
        do {
            _ = try await complete(
                system: "Reply with the single word: ready",
                messages: [.user("ping")],
                maxTokens: 16
            )
            return .ok
        } catch let error as ClientError {
            if case .http(let status, _) = error, status == 401 {
                return .failed("The key was rejected")
            }
            return .failed(error.localizedDescription)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Encode the history, optionally attaching a screenshot to the final user turn.
    private static func encode(_ messages: [Message], attachingImage base64: String?) -> [[String: Any]] {
        var encoded: [[String: Any]] = messages.map { ["role": $0.role, "content": $0.content] }
        guard let base64, let last = encoded.indices.last, encoded[last]["role"] as? String == "user" else {
            return encoded
        }
        let text = encoded[last]["content"] as? String ?? ""
        encoded[last]["content"] = [
            ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": base64]],
            ["type": "text", "text": text],
        ]
        return encoded
    }
}

/// Rolling token/cost tally, the native equivalent of `data/usage_log.jsonl`.
actor UsageLog {
    static let shared = UsageLog()

    private(set) var inputTokens = 0
    private(set) var outputTokens = 0
    private(set) var apiCalls = 0
    private(set) var ttsCalls = 0

    func record(response: [String: Any], model: String) {
        apiCalls += 1
        guard let usage = response["usage"] as? [String: Any] else { return }
        inputTokens += (usage["input_tokens"] as? Int) ?? 0
        outputTokens += (usage["output_tokens"] as? Int) ?? 0
    }

    func recordTTS() { ttsCalls += 1 }

    var summary: String {
        "\(apiCalls) API calls · \(inputTokens) in / \(outputTokens) out tokens · \(ttsCalls) TTS calls"
    }
}
