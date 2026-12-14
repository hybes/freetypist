import AppKit
import Foundation

/// High-speed local phrase & N-gram completer integrated with LearningEngine and macOS NSSpellChecker.
/// Used for instant <2ms predictions when a high-confidence match exists. Never returns generic filler.
public struct OfflinePredictor: Sendable {
    public init() {}

    /// Copy the spelling of a distinctive word the writer has already used
    /// in this draft. Never choose between competing endings or read history.
    static func matchingDraftSuffix(_ preceding: String) -> String? {
        guard preceding.last?.isLetter == true else { return nil }
        let draft = preceding.suffix(700)
        let words = draft.split(whereSeparator: \.isWhitespace)
        guard let stem = words.last, words.count > 1, (4...32).contains(stem.count),
              stem.allSatisfy(\.isLetter),
              stem.count >= 6 || stem.contains(where: \.isUppercase) else { return nil }
        var match: String?
        for token in words.dropLast() {
            let word = token.trimmingCharacters(in: .punctuationCharacters)
            guard word.hasPrefix(stem), word.allSatisfy(\.isLetter) else { continue }
            guard (stem.count + 2...40).contains(word.count), match == nil || match == word else { return nil }
            match = word
        }
        guard let match, !SecretSanitizer.containsSecrets(String(draft)) else { return nil }
        return String(match.dropFirst(stem.count))
    }

    public static func isLikelyPartialWordContinuation(stem: String, continuation: String) -> Bool {
        let lowerStem = stem.lowercased()
        let firstContWord = String(continuation.split(whereSeparator: \.isWhitespace).first ?? "").trimmingCharacters(in: .punctuationCharacters).lowercased()
        guard !lowerStem.isEmpty && !firstContWord.isEmpty else { return false }
        let combined = lowerStem + firstContWord
        if lexiconSet.contains(combined) { return true }
        let checker = NSSpellChecker.shared
        // Do not merge two complete words because a proper-name dictionary happens
        // to accept their concatenation (for example "as" + "I" -> "asI").
        if checker.checkSpelling(of: lowerStem, startingAt: 0, language: "en_GB",
            wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound { return false }
        let range = checker.checkSpelling(of: combined, startingAt: 0, language: "en_GB",
            wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        return range.location == NSNotFound
    }

    public func complete(context: PromptContext, tone: TonePreset, settings: AppSettings = .shared) -> String {
        let preceding = context.precedingText
        let trimmed = preceding.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // Do not autocomplete if the user is typing a shortcode (:...), slash command (/...), @mention, or URL
        if let lastToken = trimmed.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).last {
            let tok = String(lastToken)
            if tok.hasPrefix(":") || tok.hasPrefix("/") || tok.hasPrefix("@") || tok.hasPrefix("#") || tok.contains("://") {
                return ""
            }
        }

        // 2. Constant Learning Engine (Personalization Booster N-grams & Vocabulary from user's own history)
        if settings.canUseWritingHistory(in: context.bundleIdentifier),
           let learned = LearningEngine.shared.predictFromLearnedHistory(
            precedingText: preceding,
            strength: settings.personalizationStrength
        ) {
            return learned
        }

        // 3. Deep On-Device Context Match (Window Thread, Cross-App Trail & Clipboard Entities)
        if let contextual = deepContextMatch(preceding: preceding, trimmed: trimmed, context: context) {
            return contextual
        }

        // 4. High-Confidence Multi-Word Phrase Match
        if let phrase = longestPhraseMatch(in: trimmed, avoiding: preceding) {
            return preceding.last?.isWhitespace == true ? phrase : " " + phrase
        }

        // 5. Partial Word Completion (lexicon + macOS NSSpellChecker for mid-word typing)
        if let partial = completePartialWord(preceding) {
            return partial
        }

        return ""
    }

    private func deepContextMatch(preceding: String, trimmed: String, context: PromptContext) -> String? {
        let combinedContext = [context.deepContextSummary, context.clipboardSnippet ?? "", context.windowTitle ?? ""].joined(separator: "\n")
        guard !combinedContext.isEmpty else { return nil }

        let lowerTrimmed = trimmed.lowercased()

        // A. Direct URL / Link completion from Clipboard or Active Window
        if lowerTrimmed.hasSuffix("here is the link") ||
           lowerTrimmed.hasSuffix("check out the link") ||
           lowerTrimmed.hasSuffix("see the pr at") ||
           lowerTrimmed.hasSuffix("the url is") {
            if let urlRange = combinedContext.range(of: "https?://[^\\s|\\]]+", options: .regularExpression) {
                let url = String(combinedContext[urlRange])
                if !preceding.contains(url) {
                    return preceding.last?.isWhitespace == true ? url : ": \(url)"
                }
            }
        }

        return nil
    }

    // MARK: - High-Confidence Natural Phrase Bank

    // Complete conventional turns of phrase without assuming a project, a
    // meeting, a date or the outcome of a task from a generic lead-in.
    private let phrases: [(trigger: String, completion: String)] = [
        ("thank you for", "your help"),
        ("thanks so much for", "your help"),
        ("let me know if", "you have any questions"),
        ("let me know what", "you think"),
        ("let me know when", "you are free"),
        ("looking forward to", "hearing from you"),
        ("hope you're having", "a good day"),
        ("feel free to", "get in touch"),
        ("just wanted to follow", "up"),
        ("just wanted to check", "in"),
        ("sounds good to", "me"),
        ("in order to", "make sure"),
        ("don't hesitate to", "get in touch"),
        ("have a great", "day"),
        ("sorry for the", "delay"),
        ("apologies for the", "delay")
    ]

    private func longestPhraseMatch(in trimmed: String, avoiding text: String) -> String? {
        let lower = trimmed.lowercased()
        return phrases.filter { phrase in
            guard lower.hasSuffix(phrase.trigger) else { return false }
            let previous = lower.dropLast(phrase.trigger.count).last
            return (previous == nil || previous?.isWhitespace == true)
                && !alreadyUsed(phrase.completion, in: text)
        }.max { $0.trigger.count < $1.trigger.count }?.completion
    }

    // MARK: - Partial words (Curated Lexicon + macOS NSSpellChecker)

    private static let lexicon: [String] = [
        "about", "actually", "additional", "application", "architecture", "automatically", "autocomplete", "available",
        "because", "before", "between", "building", "complete", "completion", "configuration", "context", "conversation",
        "continue", "could", "customer", "definitely", "deployment", "development", "different", "discussion", "documentation",
        "environment", "everything", "experience", "feedback", "features", "following", "forward", "function",
        "general", "generation", "however", "immediately", "implementation", "important", "information", "including", "instead", "integration",
        "language", "learning", "looking", "management", "message", "necessary", "notification",
        "opportunity", "optimization", "organization", "particular", "performance", "personalization", "possible", "prediction", "previously", "probably", "problem", "process", "production", "project",
        "question", "quickly", "recently", "recommendation", "regarding", "release", "repository", "request", "required", "resolution", "resource", "response", "results", "review",
        "schedule", "security", "separate", "settings", "significant", "solution", "something", "specific", "standard", "structure", "successful", "suggestions", "summary", "support", "system",
        "technical", "technology", "temperature", "template", "therefore", "through", "together", "tomorrow", "training",
        "understand", "unfortunately", "updated", "validation", "version", "whether", "without", "working", "yesterday"
    ]

    private static let lexiconSet: Set<String> = Set(lexicon.map { $0.lowercased() })

    static func canExtendStem(_ stem: String) -> Bool {
        guard stem.count >= 4, stem.allSatisfy(\.isLetter), !lexiconSet.contains(stem.lowercased()) else { return false }
        return ["en_GB", "en_US"].allSatisfy { language in
            NSSpellChecker.shared.checkSpelling(of: stem, startingAt: 0, language: language,
                wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location != NSNotFound
        }
    }

    private func completePartialWord(_ preceding: String) -> String? {
        guard preceding.last?.isLetter == true, let token = preceding.split(whereSeparator: \.isWhitespace).last,
              Self.canExtendStem(String(token)) else { return nil }
        let lower = token.lowercased()
        let matches = Self.lexicon.filter { $0.hasPrefix(lower) }
        // Never settle a tie by taking the first alphabetical match.
        if matches.count == 1, let word = matches.first, word.count >= token.count + 2 {
            return String(word.dropFirst(token.count))
        }
        guard matches.isEmpty, token.count >= 5 else { return nil }
        let range = NSRange(location: 0, length: token.utf16.count)
        let completions = NSSpellChecker.shared.completions(forPartialWordRange: range,
            in: String(token), language: "en_GB", inSpellDocumentWithTag: 0) ?? []
        let candidates = completions.filter { $0.allSatisfy(\.isLetter) && $0.lowercased().hasPrefix(lower) }
        guard candidates.count == 1, let word = candidates.first,
              (2...10).contains(word.count - token.count) else { return nil }
        return String(word.dropFirst(token.count))
    }

    // MARK: - Helpers

    private func alreadyUsed(_ completion: String, in text: String) -> Bool {
        let needle = completion.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= 10 else { return false }
        return text.lowercased().contains(needle)
    }
}
