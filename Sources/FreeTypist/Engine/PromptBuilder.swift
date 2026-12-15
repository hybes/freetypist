import Foundation

public struct PromptContext: Sendable {
    public let precedingText: String
    public let followingText: String
    public let appName: String
    public let bundleIdentifier: String?
    public let domain: String?
    public let windowTitle: String?
    public let clipboardSnippet: String?
    public let deepContextSummary: String
    public let personaDescription: String
    public let toneInstruction: String
    public let dictionary: [String: String]
    public let learnedSamples: [String]
    public let maxWords: Int
    public let isAutomatic: Bool

    public init(
        precedingText: String,
        followingText: String = "",
        appName: String = "App",
        bundleIdentifier: String? = nil,
        domain: String? = nil,
        windowTitle: String? = nil,
        clipboardSnippet: String? = nil,
        deepContextSummary: String = "",
        personaDescription: String = "",
        toneInstruction: String = "",
        dictionary: [String: String] = [:],
        learnedSamples: [String] = [],
        maxWords: Int = 8,
        isAutomatic: Bool = false
    ) {
        self.precedingText = precedingText
        self.followingText = followingText
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.domain = domain
        self.windowTitle = windowTitle
        self.clipboardSnippet = clipboardSnippet
        self.deepContextSummary = deepContextSummary
        self.personaDescription = personaDescription
        self.toneInstruction = toneInstruction
        self.dictionary = dictionary
        self.learnedSamples = learnedSamples
        self.maxWords = maxWords
        self.isAutomatic = isAutomatic
    }
}

struct CompletionPrompt {
    let messages: [[String: String]]
    let regeneratedPrefix: String
    let grammar: String?

    var prefill: String? {
        guard messages.last?["role"] == "assistant" else { return nil }
        return messages.last?["content"]
    }
}

public struct PromptBuilder {
    private static let draftLimit = 700

    public static func buildSystemPrompt(context: PromptContext, includesDraft: Bool = false) -> String {
        var instructions: [String] = []
        // Keep the system prefix stable across sentence boundaries so the
        // server can reuse it instead of processing the whole prompt again.
        let task = "Continue the writer's exact text by just a few predictable words. Match the language and point of view. Stay on the current topic. Do not answer, explain or invent details."
        let output = includesDraft
            ? "Return the draft with the added words only."
            : "Return only the words to append."
        instructions.append("\(task) \(output)")

        if !context.toneInstruction.isEmpty {
            instructions.append("Tone & Style: \(context.toneInstruction.prefix(300))")
        }

        if !context.personaDescription.isEmpty {
            instructions.append("Custom AI Instructions: \(context.personaDescription.prefix(600))")
        }

        return instructions.joined(separator: "\n\n")
    }

    public static func buildUserPrompt(context: PromptContext, continuationOnly: Bool = true) -> String {
        buildUserPrompt(context: context, draft: promptDraft(context), continuationOnly: continuationOnly)
    }

    private static func promptDraft(_ context: PromptContext) -> String {
        let before = String(context.precedingText.suffix(draftLimit))
        return AppSettings.shared.sanitizeSecretsLocally ? SecretSanitizer.sanitize(before).sanitized : before
    }

    private static func buildUserPrompt(context: PromptContext, draft: String, continuationOnly: Bool) -> String {
        // Background belongs in the data message. Keeping the system instruction
        // stable also lets the local server reuse its prompt cache while typing.
        var parts: [String] = []
        if context.bundleIdentifier != "com.freetypist.playground" {
            let background = [context.deepContextSummary, context.clipboardSnippet ?? "", context.windowTitle ?? ""]
                .flatMap { $0.components(separatedBy: .newlines) }
                .filter { !$0.isEmpty && isRelevantBackground($0, to: draft) }.joined(separator: "\n")
            if !background.isEmpty {
                parts.append("<background>\n\(background.prefix(600))\n</background>")
            }
        }
        if !context.learnedSamples.isEmpty {
            let samples = context.learnedSamples.prefix(2).map { String($0.suffix(120)) }.joined(separator: "\n")
            parts.append("<writing_style_examples>\n\(samples)\n</writing_style_examples>")
        }
        parts.append("Draft: \(draft)")
        if !context.followingText.isEmpty {
            let after = String(context.followingText.prefix(160))
            let shouldSanitize = AppSettings.shared.sanitizeSecretsLocally
            parts.append("<after>\(shouldSanitize ? SecretSanitizer.sanitize(after).sanitized : after)</after>")
        }
        if continuationOnly { parts.append("Missing continuation:") }
        return parts.joined(separator: "\n")
    }

    /// Regenerate the final word under an exact prefix constraint. Starting
    /// generation halfway through a model token otherwise produces misspellings
    /// such as "perform" + "ace", even with a larger model. Only the new suffix
    /// reaches the editor; the writer's existing text is never replaced.
    static func completionPrompt(context: PromptContext) -> CompletionPrompt {
        let prefix = promptDraft(context)
        // Space-prefixed word tokens must remain available to the model. A
        // literal trailing space in the prefill splits that token boundary and
        // biases the next token towards numbers/symbols. Output normalisation
        // still uses the exact cursor text, so no user whitespace is removed.
        var draft = prefix
        while draft.last?.isWhitespace == true { draft.removeLast() }
        var regenerated = ""
        var grammar: String?
        if context.precedingText.last?.isWhitespace != true,
           let wordRange = draft.range(of: #"[\p{L}\p{M}]+(?:['’][\p{L}\p{M}]*)?$"#, options: .regularExpression) {
            let word = String(draft[wordRange])
            // Keep paragraph breaks in the prefill. Regenerating a newline
            // would be removed by stream cleanup (or hit the double-newline
            // stop sequence), hiding completions for the first word of a line.
            var start = wordRange.lowerBound
            while start > draft.startIndex {
                let previous = draft.index(before: start)
                guard draft[previous] == " " || draft[previous] == "\t" else { break }
                start = previous
            }
            regenerated = String(draft[start...])
            draft.removeSubrange(start...)
            // Short function words and pronouns must stay whole: "on" must not
            // become "once", nor "I" become "I'm" just because space was omitted.
            let wholeWords: Set<String> = ["i", "you", "he", "she", "it", "we", "they", "that", "there", "who",
                "to", "on", "in", "and", "or", "the", "a", "an", "if", "of", "for", "is", "as", "at", "be", "but", "so"]
            let literal = String(data: try! JSONEncoder().encode(regenerated), encoding: .utf8)!
            let tail = wholeWords.contains(word.lowercased())
                ? #"([ \t.!?,;:] [^\n\r]*)?"#
                : #"[^\n\r]*"#
            grammar = "root ::= \(literal) \(tail)"
        } else if context.precedingText.last?.isWhitespace == true {
            // An append-only suggestion cannot move an existing space to put
            // punctuation before it. Ask for a word instead of "works , and".
            grammar = #"root ::= " "? [^\n\r \t,.;:!?'’] [^\n\r]*"#
        } else if context.precedingText.last.map({ ".!?".contains($0) }) == true {
            // A complete sentence often yields an immediate end-of-turn token.
            // Require a new word with its own space, never a second full stop.
            grammar = #"root ::= " " [^\n\r \t,.;:!?'’] [^\n\r]*"#
        }
        // Short idioms demonstrate the output format without supplying a
        // subject (such as a mobile menu) for an unrelated draft to inherit.
        let messages = [
            ["role": "system", "content": buildSystemPrompt(context: context, includesDraft: true)],
            ["role": "user", "content": "Draft: I wanted to let"],
            ["role": "assistant", "content": "I wanted to let you know."],
            ["role": "user", "content": "Draft: As soon as"],
            ["role": "assistant", "content": "As soon as possible."],
            ["role": "user", "content": buildUserPrompt(context: context, draft: prefix, continuationOnly: false)],
            ["role": "assistant", "content": draft]
        ]
        return CompletionPrompt(messages: messages, regeneratedPrefix: regenerated, grammar: grammar)
    }

    static func completionMessages(context: PromptContext) -> [[String: String]] {
        completionPrompt(context: context).messages
    }

    private static let commonWords: Set<String> = [
        "thank", "thanks", "please", "should", "could", "would", "there", "their", "about", "this",
        "that", "with", "have", "been", "will", "your", "just", "think", "need", "want", "like",
        "make", "from", "what", "when", "where", "more", "some", "them", "they", "here", "know"
    ]

    static func contextWords(in text: String) -> Set<String> {
        Set(text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .filter { $0.count >= 4 }.map(String.init)).subtracting(commonWords)
    }

    static func currentTopic(in prefix: String) -> String {
        String(prefix.suffix(240).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last ?? "")
    }

    static func isRelevantBackground(_ background: String, to prefix: String) -> Bool {
        return contextWords(in: currentTopic(in: prefix)).intersection(contextWords(in: background)).count >= 2
            || (prefix.lowercased().hasSuffix("the link") && background.contains("https://"))
    }

    static func stripModelControlText(_ raw: String) -> String {
        guard raw.contains("<") else { return raw.trimmingCharacters(in: .newlines) }
        var text = raw

        // 1. Remove closed or unclosed thinking tags (<think>...</think>, <|thought|>...<turn|>, <|thought|>...<|thought|>)
        let thinkPatterns = [
            "<think>[\\s\\S]*?</think>",
            "<\\|thought\\|>[\\s\\S]*?<turn\\|>",
            "<\\|thought\\|>[\\s\\S]*?</\\|thought\\|>",
            "<\\|thought\\|>[\\s\\S]*?<\\|thought\\|>",
            "^<think>[\\s\\S]*$",
            "^<\\|thought\\|>[\\s\\S]*$"
        ]
        for pattern in thinkPatterns {
            if let range = text.range(of: pattern, options: .regularExpression) {
                text.removeSubrange(range)
            }
        }

        // Strip special chat template tokens if leaked
        for token in ["<end_of_turn>", "<|im_end|>", "<|eot_id|>", "<turn|>", "<|end|>"] {
            text = text.replacingOccurrences(of: token, with: "")
        }
        return text.trimmingCharacters(in: .newlines)
    }

    /// Return nil while more words can arrive. If the limit cuts a phrase at
    /// "and" or "for the", stop before it without changing the leading space.
    static func finishAtWordLimit(_ text: String, maxWords: Int) -> String? {
        guard maxWords > 0 else { return nil }
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count >= maxWords else { return nil }
        var count = maxWords
        if count > 1, ["a", "an", "the", "my", "your", "his", "our", "their", "its"].contains(words[count - 1]) {
            count -= 1
            if count > 1, ["for", "of", "to", "with", "in", "on", "at"].contains(words[count - 1]) {
                count -= 1
            }
        }
        if count > 1, ["and", "or", "but"].contains(words[count - 1]) { count -= 1 }
        return String(text[..<words[count - 1].endIndex])
    }

    public static func cleanCompletionText(_ raw: String, precedingText: String, maxWords: Int = 12,
                                          truncated: Bool = false, preservesWordBoundary: Bool = false) -> String {
        var text = stripModelControlText(raw)
        guard !text.isEmpty else { return "" }

        // 2. Strip markdown code fences if wrapped
        var wasCodeBlock = false
        if text.hasPrefix("```") {
            wasCodeBlock = true
            let lines = text.components(separatedBy: "\n")
            if lines.count >= 3 && lines.last?.hasPrefix("```") == true {
                text = lines.dropFirst().dropLast().joined(separator: "\n")
            } else if lines.count >= 2 {
                text = lines.dropFirst().joined(separator: "\n")
            }
        }

        // 3. Strip leading/trailing quotes if the model wrapped the response in quotes
        if (text.hasPrefix("\"") && text.hasSuffix("\"") && text.count > 1) ||
           (text.hasPrefix("'") && text.hasSuffix("'") && text.count > 1) {
            text = String(text.dropFirst().dropLast())
        }

        // 4. Remove common conversational prefixes
        let commonPrefixes = [
            "Sure, here is the continuation: ",
            "Here's the completion: ",
            "Immediate continuation: ",
            "Continuation: ",
            "Next words: "
        ]
        for prefix in commonPrefixes {
            if text.lowercased().hasPrefix(prefix.lowercased()) {
                text = String(text.dropFirst(prefix.count))
            }
        }

        // A prediction may append words, but must not turn a complete pronoun
        // into a different word ("I" + "'m"). An apostrophe the user already
        // typed is different: "I'" + "m ready" remains a valid completion.
        // Only the prompt's draft can be echoed. Avoid scanning an entire document
        // for each word in a streaming response.
        let draft = String(precedingText.suffix(draftLimit))
        let draftWords = draft.split(whereSeparator: \.isWhitespace)
        let lastWord = String(draftWords.last ?? "")
        let pronouns: Set<String> = ["i", "you", "he", "she", "it", "we", "they", "that", "there", "who"]
        if pronouns.contains(lastWord.lowercased()) {
            let contraction = #"['’](?:m|s|d|re|ve|ll)\b"#
            let repeatedPronoun = NSRegularExpression.escapedPattern(for: lastWord)
            if text.range(of: #"^\s*(?:"# + repeatedPronoun + ")?" + contraction,
                          options: [.regularExpression, .caseInsensitive]) != nil { return "" }
        }

        // 5. Strip the longest repeated suffix at a word boundary. Small local models
        // sometimes echo several words of the prompt before their continuation.
        let proposed = text.split(whereSeparator: \.isWhitespace)
        let limit = min(40, draftWords.count, proposed.count)
        // Compare actual words instead of compiling up to 40 increasingly
        // long regular expressions per token. Keep the original join spacing.
        for count in stride(from: limit, through: 1, by: -1) {
            if proposed.prefix(count).elementsEqual(draftWords.suffix(count), by: {
                $0.caseInsensitiveCompare($1) == .orderedSame
            }) {
                text = String(text[proposed[count - 1].endIndex...])
                break
            }
        }

        // 6. Take first line only for inline flow
        if let firstLine = text.components(separatedBy: .newlines).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            text = firstLine
        }
        if let sentenceEnd = text.range(of: #"[.!?](?=\s|$)"#, options: .regularExpression) {
            text = String(text[...sentenceEnd.lowerBound])
        }

        // 7. Enforce word count cap from Cotypist completionLength setting
        var chunks = text.split(whereSeparator: \.isWhitespace)
        if truncated, chunks.count <= maxWords, text.last.map({ $0.isLetter || $0.isNumber }) == true {
            // A token budget can cut through a word. Keep only completed words.
            guard chunks.count > 1, let last = chunks.last else { return "" }
            text = String(text[..<last.startIndex]).trimmingCharacters(in: .newlines)
            chunks = text.split(whereSeparator: \.isWhitespace)
        }
        if chunks.count > maxWords && maxWords > 0 {
            let leadingSpace = text.first?.isWhitespace == true ? " " : ""
            text = leadingSpace + chunks.prefix(maxWords).joined(separator: " ")
        }

        // Reject loops instead of presenting an old sentence as a new completion.
        func words(_ value: String) -> [String] {
            value.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        }
        // Wait for the writer to begin their name.
        if draftWords.last?.lowercased() == "is",
           draft.trimmingCharacters(in: .whitespacesAndNewlines).suffix(24)
            .range(of: #"(?i)\bmy (?:first |last |full )?name is$"#, options: .regularExpression) != nil {
            return ""
        }
        let proposedWords = words(text)
        // A chat model can switch speakers at a pause. Reject the opening
        // word too so a streamed reply never briefly appears under the cursor.
        if let boundary = draft.last(where: { !$0.isWhitespace }), "-–—.?!".contains(boundary),
           let first = proposedWords.first,
           ["yes", "no", "sure", "certainly", "absolutely", "indeed", "okay", "ok"].contains(first)
            || (boundary == "?" && first == "because")
            || proposedWords.starts(with: ["of", "course"])
            || proposedWords.starts(with: ["thanks", "for", "sharing"])
            || proposedWords.starts(with: ["i", "can", "help"])
            || proposedWords.starts(with: ["as", "an", "ai"]) {
            return ""
        }
        if proposedWords.count >= 3 {
            let opening = proposedWords.prefix(3)
            let beforeWords = words(draft)
            if beforeWords.indices.contains(where: { beforeWords[$0...].starts(with: opening) }) {
                return ""
            }
            var seen = Set<String>()
            for index in 0...(proposedWords.count - 3) {
                let phrase = proposedWords[index..<(index + 3)].joined(separator: " ")
                guard seen.insert(phrase).inserted else { return "" }
            }
        }

        // 8. Normalize leading space
        if precedingText.last?.isWhitespace == true {
            text = String(text.drop(while: { $0 == " " || $0 == "\t" }))
        } else if !preservesWordBoundary && !wasCodeBlock && !text.isEmpty && text.first?.isLetter == true && !precedingText.isEmpty {
            // Add leading space if starting a new word after a completed word
            let completesTypedApostrophe = precedingText.last.map { "'’".contains($0) } == true
                && text.range(of: #"^(?:m|s|d|re|ve|ll|t)\b"#, options: .regularExpression) != nil
            if !completesTypedApostrophe && (precedingText.last?.isLetter != true ||
                !OfflinePredictor.isLikelyPartialWordContinuation(stem: lastWord, continuation: text)) {
                text = " " + text
            }
        }

        return text
    }
}
