import Combine
import Foundation

@MainActor
final class OllamaStatus: ObservableObject {
    static let shared = OllamaStatus()
    @Published private(set) var fallbackReason: String?
    private var unavailable: OllamaTarget?
    private var retryAfter = ContinuousClock.now

    func reset() {
        unavailable = nil
        if fallbackReason != nil { fallbackReason = nil }
    }

    fileprivate func failed(_ target: OllamaTarget, error: Error) {
        unavailable = target
        retryAfter = .now + .seconds(15)
        fallbackReason = ((error as? OllamaError) ?? .unreachable).localizedDescription
    }

    fileprivate func canTry(_ target: OllamaTarget) -> Bool {
        unavailable != target || .now >= retryAfter
    }
}

private struct OllamaTarget: Equatable, Sendable {
    let peerID: String?
    let model: String

    @MainActor
    init?(settings: AppSettings, bundleID: String?) {
        guard settings.isEnabled, !settings.isAppExcluded(bundleIdentifier: bundleID) else { return nil }
        switch settings.provider(for: bundleID) {
        case .ollama: peerID = nil
        case .tailscale: peerID = settings.tailscalePeerID
        default: return nil
        }
        model = settings.modelName
    }
}

public struct OllamaProvider: ModelProvider {
    private let discovery: OllamaDiscovery

    public init() { discovery = .shared }
    init(discovery: OllamaDiscovery) { self.discovery = discovery }

    public func complete(context: PromptContext, settings: AppSettings) async throws -> (text: String, latencyMs: Int) {
        try await complete(context: context, settings: settings, onProgress: { _, _ in })
    }

    @MainActor
    public func complete(context: PromptContext, settings: AppSettings,
                         onProgress: @escaping @Sendable (String, Int) async -> Void) async throws -> (text: String, latencyMs: Int) {
        try Task.checkCancellation()
        let status = OllamaStatus.shared
        guard let target = OllamaTarget(settings: settings, bundleID: context.bundleIdentifier),
              status.canTry(target),
              let prompt = await Self.promptContext(context, remote: target.peerID != nil) else {
            return try await MockProvider().complete(context: context, settings: settings)
        }
        let start = DispatchTime.now()
        func checkSelection() throws {
            try Task.checkCancellation()
            guard OllamaTarget(settings: settings, bundleID: context.bundleIdentifier) == target else {
                throw CancellationError()
            }
        }
        do {
            try checkSelection()
            let url = try await discovery.endpoint(peerID: target.peerID, model: target.model)
            try checkSelection()
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 1.5
            // Small models finish partial words much more reliably when they
            // can regenerate the beginning. Never spend a long draft's worth
            // of tokens before the writer sees their first suggested word.
            let repeatDraft = prompt.precedingText.utf8.count <= 64
            let prefixTokens = repeatDraft ? prompt.precedingText.utf8.count / 3 + 3 : 0
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": target.model, "stream": true, "think": false,
                "system": PromptBuilder.buildSystemPrompt(context: prompt, includesDraft: repeatDraft),
                "prompt": PromptBuilder.buildUserPrompt(context: prompt, continuationOnly: !repeatDraft),
                "options": ["temperature": settings.temperature,
                            "num_predict": settings.completionLength.maxTokens + prefixTokens]
            ])
            let result = try await generate(request, context: prompt, start: start, onProgress: onProgress)
            try checkSelection()
            status.reset()
            if result.isEmpty {
                return try await MockProvider().complete(context: context, settings: settings)
            }
            return (result, Self.elapsed(start))
        } catch {
            try checkSelection()
            status.failed(target, error: error)
            return try await MockProvider().complete(context: context, settings: settings)
        }
    }

    /// Check before clipping so a prefix such as "password=" cannot be cut
    /// away while its value is still included. Build a fresh context rather
    /// than removing fields from a prompt that may grow as features are added.
    static func promptContext(_ context: PromptContext, remote: Bool) async -> PromptContext? {
        guard !SecretSanitizer.isPrivateWindow(context.windowTitle),
              !SecretSanitizer.containsSecrets(context.precedingText) else { return nil }
        guard remote else { return context }
        let text = context.precedingText
        let start = text.lastIndex(where: \.isNewline).map { text.index(after: $0) } ?? text.startIndex
        let draft = String(text[start...].suffix(320))
        guard draft.contains(where: { !$0.isWhitespace }) else { return nil }
        return PromptContext(precedingText: draft, maxWords: context.maxWords)
    }

    private func generate(_ request: URLRequest, context: PromptContext, start: DispatchTime,
                          onProgress: @escaping @Sendable (String, Int) async -> Void) async throws -> String {
        let (bytes, response) = try await discovery.session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw OllamaError.unreachable }
        var stream = OllamaStream()
        var last = ""
        // Bound each NDJSON event before decoding. A device answering this
        // port may be sending an unrelated or unterminated response.
        var line = Data()
        for try await byte in bytes {
            if byte != 0x0a {
                guard line.count < 65_536 else { throw OllamaError.invalidResponse }
                line.append(byte)
                continue
            }
            try Task.checkCancellation()
            defer { line.removeAll(keepingCapacity: true) }
            guard let text = try stream.consume(line, context: context) else { continue }
            if stream.finished { return text }
            if !text.isEmpty, text != last {
                last = text
                await onProgress(text, Self.elapsed(start))
            }
        }
        if let text = try stream.consume(line, context: context), stream.finished { return text }
        throw OllamaError.invalidResponse
    }

    public func testConnection(settings: AppSettings) async throws -> (success: Bool, message: String, latencyMs: Int) {
        let start = DispatchTime.now()
        do {
            let peer = settings.activeProvider == .tailscale ? settings.tailscalePeerID : nil
            _ = try await discovery.endpoint(peerID: peer, model: settings.modelName)
            return (true, "Ollama is ready.", Self.elapsed(start))
        } catch {
            try Task.checkCancellation()
            return (false, ((error as? OllamaError) ?? .unreachable).localizedDescription, Self.elapsed(start))
        }
    }

    private static func elapsed(_ start: DispatchTime) -> Int {
        Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
    }
}

struct OllamaStream {
    private struct Chunk: Decodable {
        let response: String
        let done: Bool
        let done_reason: String?
    }

    private var raw = ""
    private(set) var finished = false

    mutating func consume(_ line: Data, context: PromptContext) throws -> String? {
        guard !line.isEmpty else { return nil }
        guard let chunk = try? JSONDecoder().decode(Chunk.self, from: line),
              raw.utf8.count + chunk.response.utf8.count <= 4096 else { throw OllamaError.invalidResponse }
        raw += chunk.response
        finished = chunk.done
        var candidate = raw
        if !finished {
            guard chunk.response.contains(where: \.isWhitespace),
                  let boundary = raw.lastIndex(where: \.isWhitespace) else { return nil }
            candidate = String(raw[...boundary])
        }
        // Never display the user's own words as a partial suggestion. Strip
        // the exact prefix before normalisation, even in the middle of a word.
        if candidate.hasPrefix("Draft: ") { candidate.removeFirst("Draft: ".count) }
        let draft = context.precedingText.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.hasPrefix(candidate) { return finished ? "" : nil }
        let echoed = !draft.isEmpty && candidate.hasPrefix(draft)
        if echoed { candidate.removeFirst(draft.count) }
        // Some chat templates emphasise only the words they added.
        if !draft.contains("**"), candidate.drop(while: \.isWhitespace).hasPrefix("**") {
            candidate = candidate.replacingOccurrences(of: "**", with: "")
        }
        let text = PromptBuilder.cleanCompletionText(candidate, precedingText: context.precedingText,
            maxWords: context.maxWords, truncated: chunk.done_reason == "length", preservesWordBoundary: echoed)
        if let limited = PromptBuilder.finishAtWordLimit(text, maxWords: context.maxWords) {
            finished = true
            return limited
        }
        return text
    }
}
