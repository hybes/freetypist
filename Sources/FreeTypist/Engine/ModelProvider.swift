import Foundation
import CryptoKit

/// Each engine request can resolve through the model, a cache hit or the
/// built-in predictor. Keep that information local to its task, including
/// nested fallback calls, so concurrent editors never share attribution.
@MainActor
final class PredictionOrigin {
    @TaskLocal static var current: PredictionOrigin?

    private(set) var provider: AIProviderType
    private(set) var cached = false

    init(provider: AIProviderType) { self.provider = provider }

    func usedPredictor() { provider = .mock }
    func usedCache() { cached = true }
}

public protocol ModelProvider: Sendable {
    func complete(context: PromptContext, settings: AppSettings) async throws -> (text: String, latencyMs: Int)
    func complete(context: PromptContext, settings: AppSettings,
                  onProgress: @escaping @Sendable (String, Int) async -> Void) async throws -> (text: String, latencyMs: Int)
    func testConnection(settings: AppSettings) async throws -> (success: Bool, message: String, latencyMs: Int)
}

public extension ModelProvider {
    func complete(context: PromptContext, settings: AppSettings,
                  onProgress: @escaping @Sendable (String, Int) async -> Void) async throws -> (text: String, latencyMs: Int) {
        try await complete(context: context, settings: settings)
    }
}

/// Accumulates llama.cpp's event stream. Only complete words reach the editor.
struct CompletionStream {
    private(set) var rawText = ""
    private(set) var finished = false
    private(set) var truncated = false
    private(set) var declined = false
    private var minimumLogProbability: Double?
    private var prefixBytes = 0

    init() {}

    init(context: PromptContext, prompt: CompletionPrompt) {
        guard context.isAutomatic else { return }
        // After a sentence or a dash there are many possible new thoughts.
        // Require more evidence before suggesting one unprompted.
        let atBreak = context.precedingText.last(where: { !$0.isWhitespace })
            .map { "-–—.?!".contains($0) } ?? false
        minimumLogProbability = log(atBreak ? 0.20 : 0.18)
        prefixBytes = prompt.regeneratedPrefix.utf8.count
    }

    /// Only score new words. The prefix grammar can force a low-probability
    /// stem or split a word across several tokens. Keep those parts together.
    private func confidentPrefix(_ choice: [String: Any], content: String) -> String? {
        guard let minimumLogProbability, !content.isEmpty,
              let scores = choice["logprobs"] as? [String: Any],
              let tokens = scores["content"] as? [[String: Any]],
              tokens.compactMap({ $0["token"] as? String }).joined() == content else { return nil }
        var prefix = ""
        var boundary = rawText.isEmpty || rawText.last?.isWhitespace == true
        for token in tokens {
            guard let piece = token["token"] as? String, !piece.isEmpty else { continue }
            if rawText.utf8.count + prefix.utf8.count >= prefixBytes,
               boundary || piece.first?.isWhitespace == true,
               piece.contains(where: { $0.isLetter || $0.isNumber }),
               let score = token["logprob"] as? Double, score < minimumLogProbability {
                return prefix
            }
            prefix += piece
            boundary = piece.last?.isWhitespace == true
        }
        return nil
    }

    /// A partial token cannot advance the visible word boundary.
    @discardableResult
    mutating func consume(_ line: String) throws -> Bool {
        guard line.hasPrefix("data:") else { return false }
        let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if data == "[DONE]" {
            guard !finished else { return false }
            finished = true
            return true
        }
        guard !data.isEmpty else { return false }
        let json = try JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any]
        if json?["error"] != nil { throw URLError(.badServerResponse) }
        // Still surface protocol errors, but never extend a finished suggestion.
        guard !finished, let choice = (json?["choices"] as? [[String: Any]])?.first else { return false }
        let content = (choice["delta"] as? [String: Any])?["content"] as? String ?? ""
        if let prefix = confidentPrefix(choice, content: content) {
            rawText += prefix
            // End the request before an uncertain word can be shown. The
            // earlier words, if any, are still useful and can be accepted.
            declined = rawText.utf8.dropFirst(prefixBytes).allSatisfy { $0 == 32 || $0 == 9 }
            finished = true
            return true
        }
        rawText += content
        if let reason = choice["finish_reason"] as? String {
            finished = true
            truncated = reason == "length"
        }
        return finished || content.contains(where: \.isWhitespace)
    }

    func completion(context: PromptContext, prompt: CompletionPrompt? = nil) -> String {
        guard !declined else { return "" }
        let prompt = prompt ?? PromptBuilder.completionPrompt(context: context)
        var content = PromptBuilder.stripModelControlText(rawText)
        if let draft = prompt.prefill, !draft.isEmpty {
            if !finished, draft.hasPrefix(content) { return "" }
            if content.hasPrefix(draft) { content = String(content.dropFirst(draft.count)) }
        }
        if !prompt.regeneratedPrefix.isEmpty {
            guard content.hasPrefix(prompt.regeneratedPrefix) else { return "" }
            content = String(content.dropFirst(prompt.regeneratedPrefix.count))
        }
        if !finished {
            // A token is not a word: "100" can still become "1000", and a
            // Unicode character can arrive in several model tokens. Publish
            // only through the last whitespace until the final event.
            guard let boundary = content.lastIndex(where: \.isWhitespace) else { return "" }
            content = String(content[...boundary])
        }
        return PromptBuilder.cleanCompletionText(content, precedingText: context.precedingText,
            maxWords: context.maxWords, truncated: truncated, preservesWordBoundary: true)
            .trimmingCharacters(in: .newlines)
    }
}

/// Thread-safe LRU cache to avoid redundant LLM calls when backspacing or retyping
public final class CompletionLRUCache: @unchecked Sendable {
    public static let shared = CompletionLRUCache()

    private let lock = NSLock()
    private var storage: [String: String] = [:]
    private var order: [String] = []
    private let capacity = 160

    private init() {}

    public func get(forKey key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = storage[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return value
    }

    public func set(_ value: String, forKey key: String) {
        guard !value.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if storage[key] == nil {
            order.append(key)
            if order.count > capacity, let oldest = order.first {
                order.removeFirst()
                storage.removeValue(forKey: oldest)
            }
        }
        storage[key] = value
    }

    public func clear() {
        lock.lock()
        storage.removeAll()
        order.removeAll()
        lock.unlock()
    }
}

public struct ModelProviderFactory {
    public static func provider(for type: AIProviderType) -> ModelProvider {
        switch type {
        case .localEmbedded:
            return EmbeddedLocalProvider()
        case .ollama, .tailscale:
            return OllamaProvider()
        case .mock:
            return MockProvider()
        }
    }
}

// MARK: - On-Device Embedded Local Provider
public struct EmbeddedLocalProvider: ModelProvider {
    private let allowFallback: Bool
    public init(allowFallback: Bool = true) { self.allowFallback = allowFallback }

    private func fallback(context: PromptContext, settings: AppSettings) async throws -> (text: String, latencyMs: Int) {
        guard allowFallback else {
            throw NSError(domain: "FreeTypist.LocalModel", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "The local model did not return a completion. Check that it is running, then retry."])
        }
        return try await MockProvider().complete(context: context, settings: settings)
    }

    public func complete(context: PromptContext, settings: AppSettings) async throws -> (text: String, latencyMs: Int) {
        try await complete(context: context, settings: settings, onProgress: { _, _ in })
    }

    public func complete(context: PromptContext, settings: AppSettings,
                         onProgress: @escaping @Sendable (String, Int) async -> Void) async throws -> (text: String, latencyMs: Int) {
        try Task.checkCancellation()
        let server = await MainActor.run {
            let service = LocalInferenceService.shared
            service.markActivity()
            return (ready: service.isServerRunning, url: service.baseURL, token: service.authorizationToken,
                    model: service.currentLoadedModelPath ?? LocalModelManager.shared.selectedModel.id,
                    onBattery: SystemResourceMonitor.shared.isOnBatteryPower)
        }
        try Task.checkCancellation()
        guard server.ready, let url = URL(string: server.url + "/chat/completions") else {
            return try await fallback(context: context, settings: settings)
        }

        let startTime = DispatchTime.now()
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(server.token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 3.5

        let effectiveMaxTokens: Int
        if server.onBattery && settings.batteryShorterCompletions {
            effectiveMaxTokens = min(14, settings.completionLength.maxTokens)
        } else {
            effectiveMaxTokens = settings.completionLength.maxTokens
        }

        let prompt = PromptBuilder.completionPrompt(context: context)
        // Use the prompt we actually send, including the requested output limit.
        // This avoids re-reading and scrubbing the same draft for the cache.
        let keyParts = prompt.messages.map { $0["content"] ?? "" } + [
            prompt.grammar ?? "", server.model, settings.selectedLoRAAdapterPath, String(settings.temperature),
            String(settings.topP), String(settings.topK), String(settings.repeatPenalty),
            String(context.maxWords), String(effectiveMaxTokens), String(context.isAutomatic)
        ]
        // The cache never needs to retain the writer's draft or other context.
        let cacheKey = Data(SHA256.hash(data: try JSONEncoder().encode(keyParts))).base64EncodedString()
        if allowFallback, let cached = CompletionLRUCache.shared.get(forKey: cacheKey) {
            await PredictionOrigin.current?.usedCache()
            return (cached, elapsedMilliseconds())
        }
        var body: [String: Any] = [
            "messages": prompt.messages,
            "max_tokens": min(effectiveMaxTokens, max(8, context.maxWords * 2 + 4)) + (prompt.regeneratedPrefix.isEmpty ? 0 : 8),
            "temperature": settings.temperature,
            "top_p": settings.topP,
            "top_k": settings.topK,
            "repeat_penalty": settings.repeatPenalty,
            "cache_prompt": true,
            "id_slot": 0,
            "reasoning_format": "none",
            "chat_template_kwargs": ["enable_thinking": false],
            "stop": ["\n\n", "<end_of_turn>", "<|im_end|>", "<|eot_id|>", "<turn|>"],
            "stream": true
        ]
        if let grammar = prompt.grammar { body["grammar"] = grammar }
        if context.isAutomatic {
            body["logprobs"] = true
            body["top_logprobs"] = 1
        }

        var lastShown = ""
        func elapsedMilliseconds() -> Int {
            Int((DispatchTime.now().uptimeNanoseconds - startTime.uptimeNanoseconds) / 1_000_000)
        }
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            try Task.checkCancellation()
            let (bytes, response) = try await PrivateInferenceSession.shared.bytes(for: request)
            defer { bytes.task.cancel() }
            try Task.checkCancellation()

            guard let httpResponse = response as? HTTPURLResponse, (200...299).contains(httpResponse.statusCode) else {
                return try await fallback(context: context, settings: settings)
            }

            var stream = CompletionStream(context: context, prompt: prompt)
            var cleaned = ""
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard try stream.consume(line) else { continue }
                cleaned = stream.completion(context: context, prompt: prompt)
                // Release the single inference slot as soon as the requested
                // number of complete words is visible.
                let limited = PromptBuilder.finishAtWordLimit(cleaned, maxWords: context.maxWords)
                if let limited { cleaned = limited }
                if !cleaned.trimmingCharacters(in: .whitespaces).isEmpty, cleaned != lastShown {
                    lastShown = cleaned
                    await onProgress(cleaned, elapsedMilliseconds())
                }
                if stream.finished || limited != nil { break }
            }
            try Task.checkCancellation()
            if allowFallback, !cleaned.isEmpty { CompletionLRUCache.shared.set(cleaned, forKey: cacheKey) }
            // An empty or rejected model result means there is no useful suggestion.
            // Do not replace it with an unrelated memorised phrase.
            return (cleaned, elapsedMilliseconds())
        } catch {
            try Task.checkCancellation()
            if !allowFallback { throw error }
            if !lastShown.isEmpty { return (lastShown, elapsedMilliseconds()) }
            return try await fallback(context: context, settings: settings)
        }
    }

    public func testConnection(settings: AppSettings) async throws -> (success: Bool, message: String, latencyMs: Int) {
        let startTime = DispatchTime.now()
        let port = await MainActor.run { LocalInferenceService.shared.serverPort }
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else {
            return (false, "Invalid local URL", 0)
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 2.0

        do {
            let (_, response) = try await PrivateInferenceSession.shared.data(for: req)
            let endTime = DispatchTime.now()
            let latencyMs = Int((endTime.uptimeNanoseconds - startTime.uptimeNanoseconds) / 1_000_000)

            if let http = response as? HTTPURLResponse, http.statusCode == 200 {
                return (true, "On-Device Metal Engine running (\(latencyMs)ms)", latencyMs)
            } else {
                return (false, "Local server returned status \((response as? HTTPURLResponse)?.statusCode ?? 0)", latencyMs)
            }
        } catch {
            return (false, "Metal engine is unavailable; the built-in predictor is available.", 0)
        }
    }
}

// MARK: - Smart Local Predictor Fallback
public struct MockProvider: ModelProvider {
    public init() {}

    public func complete(context: PromptContext, settings: AppSettings) async throws -> (text: String, latencyMs: Int) {
        try Task.checkCancellation()
        let start = DispatchTime.now()
        await PredictionOrigin.current?.usedPredictor()
        let text = OfflinePredictor().complete(context: context, tone: settings.effectiveTone(for: context.bundleIdentifier),
                                               settings: settings)
        let cleaned = PromptBuilder.cleanCompletionText(text, precedingText: context.precedingText,
            maxWords: context.maxWords, preservesWordBoundary: true)
        let result = PromptBuilder.finishAtWordLimit(cleaned, maxWords: context.maxWords) ?? cleaned
        return (result, Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000))
    }

    public func testConnection(settings: AppSettings) async throws -> (success: Bool, message: String, latencyMs: Int) {
        return (true, "Smart Local Predictor is ready", 0)
    }
}
