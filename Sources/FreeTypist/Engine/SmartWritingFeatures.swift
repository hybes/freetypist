import Cocoa
import Foundation

// MARK: - Emoji Preferences
public enum EmojiSkinTone: String, CaseIterable, Identifiable, Codable, Sendable {
    case neutral = "Neutral (Default)"
    case light = "Light"
    case mediumLight = "Medium-Light"
    case medium = "Medium"
    case mediumDark = "Medium-Dark"
    case dark = "Dark"

    public var id: String { rawValue }

    public var modifierScalar: String {
        switch self {
        case .neutral: return ""
        case .light: return "\u{1F3FB}"
        case .mediumLight: return "\u{1F3FC}"
        case .medium: return "\u{1F3FD}"
        case .mediumDark: return "\u{1F3FE}"
        case .dark: return "\u{1F3FF}"
        }
    }
}

public enum EmojiGenderPreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case neutral = "Person (Neutral)"
    case female = "Woman (Female)"
    case male = "Man (Male)"

    public var id: String { rawValue }
}

public struct EmojiCandidate: Identifiable, Equatable, Sendable {
    public var id: String { shortcode + emoji }
    public let shortcode: String
    public let emoji: String
    public let description: String
    public let replacementLength: Int
}

public struct AutocorrectSuggestion: Equatable, Sendable {
    public let misspelledWord: String
    public let correctedWord: String
    public let replacementLength: Int
    /// A correction can precede the cursor or extend on both sides of it.
    public var replacementRange: NSRange? = nil
    public var resultCaret: Int? = nil
}

public struct WordAlternativeItem: Identifiable, Equatable, Sendable {
    public let index: Int
    public let text: String
    public let label: String
    public var id: Int { index }
}

/// High-precision Inline Autocorrect, Grammar/Contraction Fixer, Synonym Lookup, and Shortcode Expander.
public struct SmartWritingFeatures: Sendable {
    // MARK: - 1. Clean Emoji Shortcode Engine
    private static let emojiCatalog: [(shortcode: String, base: String, skinModifiable: Bool, keywords: String)] = [
        (":joy:", "😂", false, "crylaugh laugh tears funny lol lmao"),
        (":crylaugh:", "😂", false, "joy laugh tears funny lol"),
        (":rofl:", "🤣", false, "laugh rolling floor hilarious"),
        (":smile:", "😄", false, "happy grin"),
        (":blush:", "😊", false, "happy warm smile"),
        (":wink:", "😉", false, "wink"),
        (":heart_eyes:", "😍", false, "love adore"),
        (":sob:", "😭", false, "cry tears sad"),
        (":cry:", "😢", false, "sad tear"),
        (":skull:", "💀", false, "dead funny rip"),
        (":salute:", "🫡", false, "respect yes sir"),
        (":thinking:", "🤔", false, "think hmm question"),
        (":sparkles:", "✨", false, "magic stars shine new"),
        (":fire:", "🔥", false, "hot lit awesome"),
        (":rocket:", "🚀", false, "launch ship fast deploy"),
        (":tada:", "🎉", false, "party celebrate congrats"),
        (":check:", "✅", false, "done complete yes"),
        (":x:", "❌", false, "no cancel error"),
        (":warning:", "⚠️", false, "alert caution"),
        (":bulb:", "💡", false, "idea light tip"),
        (":zap:", "⚡️", false, "fast lightning bolt"),
        (":star:", "⭐️", false, "favorite best"),
        (":heart:", "❤️", false, "love red like"),
        (":100:", "💯", false, "perfect score full"),
        (":eyes:", "👀", false, "look see review"),
        (":thumbsup:", "👍", true, "yes approve good like +1"),
        (":thumbsdown:", "👎", true, "no disapprove -1"),
        (":wave:", "👋", true, "hello hi bye"),
        (":clap:", "👏", true, "applause congrats"),
        (":pray:", "🙏", true, "thanks please thank you"),
        (":raised_hands:", "🙌", true, "hooray celebrate"),
        (":muscle:", "💪", true, "strong power"),
        (":ok_hand:", "👌", true, "okay perfect"),
        (":coffee:", "☕️", false, "morning drink"),
        (":bug:", "🐛", false, "issue fix debug"),
        (":lock:", "🔒", false, "secure private"),
        (":calendar:", "📅", false, "date schedule meeting")
    ]

    private static let emoticonMap: [(emoticon: String, emoji: String, name: String)] = [
        (":-)", "🙂", "smile"),
        (":-D", "😃", "grin"),
        (";-)", "😉", "wink"),
        (":-(", "🙁", "frown"),
        ("<3", "❤️", "heart")
    ]

    public static func matchEmoji(
        in precedingText: String,
        enableShortcodes: Bool,
        enableEmoticons: Bool,
        skinTone: EmojiSkinTone,
        includeNeutralSkinTone: Bool
    ) -> [EmojiCandidate] {
        guard !precedingText.isEmpty else { return [] }

        if enableEmoticons {
            for item in emoticonMap {
                if precedingText.hasSuffix(item.emoticon) {
                    let prefixBefore = precedingText.dropLast(item.emoticon.count)
                    if prefixBefore.isEmpty || prefixBefore.last?.isWhitespace == true {
                        return [
                            EmojiCandidate(
                                shortcode: item.emoticon,
                                emoji: item.emoji,
                                description: item.name,
                                replacementLength: item.emoticon.count
                            )
                        ]
                    }
                }
            }
        }

        guard enableShortcodes else { return [] }
        let lastToken = String(precedingText.suffix(24))
        let searchToken = lastToken.hasSuffix(":") ? String(lastToken.dropLast()) : lastToken
        guard let colonIdx = searchToken.lastIndex(of: ":") else { return [] }

        let offset = searchToken.distance(from: searchToken.startIndex, to: colonIdx)
        let openingColon = lastToken.index(lastToken.startIndex, offsetBy: offset)
        let afterColon = String(lastToken[openingColon...])
        if openingColon > lastToken.startIndex {
            let beforeColonIdx = lastToken.index(before: openingColon)
            let charBefore = lastToken[beforeColonIdx]
            if !charBefore.isWhitespace && charBefore != "(" && charBefore != "[" {
                return []
            }
        }

        // Require at least 3 chars after ':' (or closing ':') so normal colons never trigger
        guard afterColon.count >= 2, !afterColon.contains(where: \.isWhitespace) else { return [] }
        let query = afterColon.trimmingCharacters(in: CharacterSet(charactersIn: ":")).lowercased()
        guard (afterColon.hasSuffix(":") ? !query.isEmpty : query.count >= 3), query.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "+" }) else {
            return []
        }

        var results: [EmojiCandidate] = []
        var seenEmojis = Set<String>()
        for entry in emojiCatalog {
            let cleanCode = entry.shortcode.trimmingCharacters(in: CharacterSet(charactersIn: ":")).lowercased()
            if cleanCode.hasPrefix(query) || cleanCode == query || entry.keywords.split(separator: " ").contains(where: { $0.hasPrefix(query) || query.contains($0) }) {
                let tonedEmoji = (entry.skinModifiable && skinTone != .neutral)
                    ? (entry.base + skinTone.modifierScalar)
                    : entry.base
                guard !seenEmojis.contains(tonedEmoji) else { continue }
                seenEmojis.insert(tonedEmoji)

                results.append(
                    EmojiCandidate(
                        shortcode: entry.shortcode,
                        emoji: tonedEmoji,
                        description: cleanCode,
                        replacementLength: afterColon.count
                    )
                )
            }
        }

        return Array(results.prefix(4))
    }

    // MARK: - 2. High-Precision Inline Autocorrect & Grammar Engine
    private static let fastCommonTypos: [String: String] = [
        // Missing apostrophes & contractions
        "im": "I'm",
        "ive": "I've",
        "dont": "don't",
        "doesnt": "doesn't",
        "didnt": "didn't",
        "cant": "can't",
        "cannot": "cannot",
        "couldn't": "couldn't",
        "couldnt": "couldn't",
        "wouldnt": "wouldn't",
        "shouldnt": "shouldn't",
        "wont": "won't",
        "isnt": "isn't",
        "arent": "aren't",
        "wasnt": "wasn't",
        "werent": "weren't",
        "hasnt": "hasn't",
        "havent": "haven't",
        "hadnt": "hadn't",
        "thats": "that's",
        "whats": "what's",
        "wheres": "where's",
        "heres": "here's",
        "theres": "there's",
        "youre": "you're",
        "theyre": "they're",
        "weve": "we've",
        "youve": "you've",
        "theyve": "they've",
        "lets": "let's",

        // Common multi-word fusions
        "alot": "a lot",
        "aswell": "as well",
        "infact": "in fact",
        "incase": "in case",
        "atleast": "at least",
        "noone": "no one",

        // High-frequency English & typing errors
        "focuso": "focus",
        "expeexperience": "experience",
        "expereince": "experience",
        "experiance": "experience",
        "teh": "the",
        "hte": "the",
        "taht": "that",
        "adn": "and",
        "nad": "and",
        "jsut": "just",
        "wiht": "with",
        "whihc": "which",
        "wich": "which",
        "waht": "what",
        "woudl": "would",
        "shoudl": "should",
        "coudl": "could",
        "abotu": "about",
        "baout": "about",
        "fro": "for",
        "fomr": "from",
        "recieve": "receive",
        "recieved": "received",
        "definately": "definitely",
        "definitly": "definitely",
        "definatly": "definitely",
        "seperate": "separate",
        "seperated": "separated",
        "occured": "occurred",
        "occuring": "occurring",
        "untill": "until",
        "wierd": "weird",
        "accomodate": "accommodate",
        "becuase": "because",
        "beacuse": "because",
        "becasue": "because",
        "thier": "their",
        "freind": "friend",
        "freinds": "friends",
        "enviroment": "environment",
        "goverment": "government",
        "immediatly": "immediately",
        "neccessary": "necessary",
        "necesary": "necessary",
        "tommorow": "tomorrow",
        "tomorow": "tomorrow",
        "tounge": "tongue",
        "truely": "truly",
        "acheive": "achieve",
        "adress": "address",
        "appearence": "appearance",
        "begining": "beginning",
        "beleive": "believe",
        "buisness": "business",
        "calender": "calendar",
        "collegue": "colleague",
        "concious": "conscious",
        "curiousity": "curiosity",
        "disapoint": "disappoint",
        "embarass": "embarrass",
        "existance": "existence",
        "foriegn": "foreign",
        "fourty": "forty",
        "garantee": "guarantee",
        "harrass": "harass",
        "independant": "independent",
        "knowlege": "knowledge",
        "liason": "liaison",
        "maintainance": "maintenance",
        "millenium": "millennium",
        "noticable": "noticeable",
        "occassion": "occasion",
        "perseverence": "perseverance",
        "posession": "possession",
        "prefered": "preferred",
        "priviledge": "privilege",
        "recomend": "recommend",
        "reccomend": "recommend",
        "refered": "referred",
        "religous": "religious",
        "remeber": "remember",
        "rember": "remember",
        "succesful": "successful",
        "successfull": "successful",
        "suprise": "surprise",
        "therefor": "therefore",
        "threshhold": "threshold",
        "unforseen": "unforeseen",
        "unfortunatly": "unfortunately",
        "availble": "available",
        "avaliable": "available",
        "diffrent": "different",
        "probaly": "probably",
        "basicly": "basically",
        "actully": "actually",
        "actualy": "actually",
        "usuall": "usual",
        "usally": "usually",
        "similiar": "similar",
        "responce": "response",
        "messaeg": "message",
        "mesage": "message",
        "pls": "please",
        "plz": "please",
        "thx": "thanks",
        "ty": "thank you"
    ]

    @MainActor
    public static func detectAutocorrect(in precedingText: String, ignoredWords: Set<String> = [],
                                        feedback: [String: SpellingFeedback] = [:]) -> AutocorrectSuggestion? {
        guard let candidate = autocorrectCandidate(in: precedingText, ignoredWords: ignoredWords),
              allowsCorrection(candidate.misspelledWord, correction: candidate.correctedWord, feedback: feedback) else { return nil }
        return candidate
    }

    @MainActor
    private static func autocorrectCandidate(in precedingText: String, ignoredWords: Set<String>) -> AutocorrectSuggestion? {
        guard !precedingText.isEmpty else { return nil }

        // Keep punctuation and spacing when accepting a correction after finishing a word.
        let suffixSpace = String(precedingText.suffix(5).reversed().prefix { " .,!?;:)]}".contains($0) }.reversed())
        guard suffixSpace.count <= 4, !suffixSpace.hasSuffix("  ") else { return nil }
        let trimmed = precedingText.dropLast(suffixSpace.count)
        let hasTrailingSingleSpace = !suffixSpace.isEmpty

        // Walk back from the caret. Splitting the whole document into tokens
        // on every key is particularly expensive in long notes.
        guard let last = lastToken(in: trimmed), last.endIndex == trimmed.endIndex,
              last.prefix(49).count <= 48 else { return nil }
        let word = String(last)

        // Ignore slash commands, shortcodes, URLs, or non-letter words
        guard word.count >= 2, word.allSatisfy(\.isLetter) else { return nil }
        if let key = AppSettings.spellingKey(word), ignoredWords.contains(key) { return nil }
        let lower = word.lowercased()
        let repLen = word.count + suffixSpace.count

        // 0. Check accidental repeated consecutive word (e.g. "the the ", "to to ", "is is ")
        if ["the", "to", "a", "an", "is", "in", "on", "of", "for", "and", "we", "it", "be", "can", "will", "just"].contains(lower),
           let previous = lastToken(in: trimmed[..<last.startIndex]), previous.lowercased() == lower,
           !trimmed[previous.endIndex..<last.startIndex].contains(where: \.isNewline) {
            let bothLen = trimmed.distance(from: previous.startIndex, to: trimmed.endIndex) + suffixSpace.count
            return AutocorrectSuggestion(
                misspelledWord: "\(previous) \(word)",
                correctedWord: String(previous) + suffixSpace,
                replacementLength: bothLen
            )
        }

        // "im" may still become "important". Repair missing apostrophes only
        // once the word is finished, and never change a valid word's meaning.
        if !hasTrailingSingleSpace,
           word.count < 3 || fastCommonTypos[lower]?.contains("'") == true { return nil }
        // The only other inline repairs allowed below eight letters are
        // repeated keys. Avoid asking macOS for guesses we would discard.
        let unfinished = !hasTrailingSingleSpace && fastCommonTypos[lower] == nil
        if unfinished, word.count < 8, repeatedKeystrokeCandidates(lower).isEmpty { return nil }
        // The spellchecker uses up to 240 UTF-16 units of preceding context.
        let context = String(precedingText.suffix(240 + repLen))
        let wordRange = NSRange(location: context.utf16.count - word.utf16.count - suffixSpace.utf16.count,
                                length: word.utf16.count)
        guard let fixed = completedWordCorrection(word, ignoredWords: ignoredWords,
                                                  context: context, wordRange: wordRange,
                                                  unfinished: unfinished) else { return nil }
        return AutocorrectSuggestion(misspelledWord: word, correctedWord: fixed + suffixSpace,
                                     replacementLength: repLen)
    }

    /// More conservative than an explicitly accepted inline suggestion.
    /// Real words, names, abbreviations and code identifiers are left alone.
    @MainActor
    private static var completedWordCache: [String: (correction: String?, checkedAt: Date)] = [:]

    // A dictionary hit is independent of the surrounding paragraph. A
    // suggested replacement still needs its exact context and feedback.
    @MainActor
    private static var dictionaryHits: [String: Date] = [:]

    @MainActor
    static func warmSpellingChecker() {
        _ = completedWordCorrection("spelling")
        _ = completedWordCorrection("speelling")
    }

    @MainActor
    static func completedWordCorrection(_ word: String, ignoredWords: Set<String> = [],
                                        feedback: [String: SpellingFeedback] = [:],
                                        context: String? = nil, wordRange: NSRange? = nil,
                                        unfinished: Bool = false) -> String? {
        guard (2...48).contains(word.count), word.allSatisfy(\.isLetter),
              word.dropFirst().allSatisfy({ !$0.isUppercase }) else { return nil }
        let now = Date()
        if let checked = dictionaryHits[word], now.timeIntervalSince(checked) < 60 { return nil }
        let lower = word.lowercased()
        guard !ambiguousWords.contains(lower), !developerTerms.contains(lower) else { return nil }
        if let key = AppSettings.spellingKey(word), ignoredWords.contains(key) { return nil }
        let fullText = (context ?? word) as NSString
        let fullRange = wordRange ?? NSRange(location: 0, length: word.utf16.count)
        guard fullRange.location >= 0, fullRange.location <= fullText.length,
              fullRange.length >= 0, fullRange.length <= fullText.length - fullRange.location,
              fullText.substring(with: fullRange) == word else { return nil }
        let start = max(0, fullRange.location - 240)
        let end = min(fullText.length, NSMaxRange(fullRange) + 240)
        let window = fullText.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        let text = fullText.substring(with: window)
        let range = NSRange(location: fullRange.location - window.location, length: fullRange.length)
        // An unfinished prefix must be reconsidered once the word ends.
        let unfinishedContext = unfinished ? (context ?? word) : nil
        let cacheKey = "\(unfinished)\u{1e}\(word)\u{1e}\(range.location)\u{1e}\(unfinishedContext ?? text)"
        if let cached = completedWordCache[cacheKey], now.timeIntervalSince(cached.checkedAt) < 60 {
            return cached.correction.flatMap { allowsCorrection(word, correction: $0, feedback: feedback) ? $0 : nil }
        }
        // Accept valid regional variants before considering a replacement.
        if ["en_GB", "en_US"].contains(where: { language in
            NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: language,
                wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }) {
            if dictionaryHits.count >= 512 { dictionaryHits.removeAll(keepingCapacity: true) }
            dictionaryHits[word] = now
            return nil
        }
        let correction = uncachedCompletedWordCorrection(word, context: text, wordRange: range,
                                                         unfinishedContext: unfinishedContext)
        // Keep only a small, short-lived in-memory vocabulary. Nothing is persisted.
        if completedWordCache.count >= 512 { completedWordCache.removeAll(keepingCapacity: true) }
        completedWordCache[cacheKey] = (correction, now)
        return correction.flatMap { allowsCorrection(word, correction: $0, feedback: feedback) ? $0 : nil }
    }

    private static func allowsCorrection(_ word: String, correction: String,
                                         feedback: [String: SpellingFeedback]) -> Bool {
        guard let key = SpellingFeedback.key(word, correction: correction),
              let preference = feedback[key] else { return true }
        let original = preference.word
        let replacement = preference.correction
        // Curated fixes and an extra repeated letter are stronger evidence than
        // a dictionary guess such as navbar → nabber. One dismissal should not
        // silence an otherwise clear spelling repair in a different sentence.
        let letters = Array(original)
        let removesRepeatedLetter = letters.indices.dropFirst().contains { index in
            letters[index] == letters[index - 1]
                && String(letters[..<index] + letters[(index + 1)...]) == replacement
        }
        let confidence = fastCommonTypos[original]?.lowercased() == replacement || removesRepeatedLetter ? 0.95 : 0.72
        return preference.allows(confidence: confidence)
    }

    @MainActor
    private static func uncachedCompletedWordCorrection(_ word: String, context: String, wordRange: NSRange,
                                                        unfinishedContext: String?) -> String? {
        let lower = word.lowercased()
        let checker = NSSpellChecker.shared
        if let fixed = fastCommonTypos[lower], fixed != lower {
            return fixed.contains("I'") ? fixed : preserveCase(original: word, replacement: fixed)
        }
        guard word.count >= 4 else { return nil }

        if let fixed = repeatedKeystrokeCorrection(word) { return fixed }
        // Do not guess at unfamiliar capitalised names.
        guard word.first?.isUppercase != true else { return nil }
        if let unfinishedContext {
            // A possible completion rules out a general correction. Asking
            // for a spelling guess first is expensive for every partial word.
            guard word.count >= 8, !hasTechnicalContext(unfinishedContext),
                  (checker.completions(forPartialWordRange: NSRange(location: 0, length: word.utf16.count),
                      in: word, language: "en_GB", inSpellDocumentWithTag: 0) ?? []).isEmpty else { return nil }
        }
        guard let fixed = checker.correction(forWordRange: wordRange,
                  in: context, language: "en_GB", inSpellDocumentWithTag: 0),
              fixed.allSatisfy(\.isLetter), fixed.lowercased() != lower,
              fixed.first == word.first, editDistance(lower, fixed.lowercased()) <= (unfinishedContext == nil ? 2 : 1) else { return nil }
        // A general dictionary is not evidence that an unfamiliar code term is
        // wrong. In technical prose keep only clear transpositions at this stage;
        // curated typos and repeated-key repairs have already been handled.
        if hasTechnicalContext(context), !isAdjacentTransposition(lower, fixed.lowercased()) { return nil }
        return fixed
    }

    private static let ambiguousWords: Set<String> = [
        "ill", "id", "form", "fro", "lets", "wont", "were", "well", "its",
        "cant", "thats", "therefor", "pls", "plz", "thx", "ty"
    ]

    private static let developerTerms: Set<String> = [
        "navbar", "navbars", "frontend", "backend", "middleware", "webhook", "webhooks",
        "onclick", "onchange", "foreach", "keyof", "typeof", "usememo", "useeffect", "usestate",
        "tailwind", "nextjs", "vite", "npm", "pnpm", "graphql", "jsonb", "prisma", "zustand",
        "devtools", "unmount", "rerender", "autofocus", "aria", "href", "src", "div", "tbody",
        "flexbox", "css", "html", "jsx", "tsx", "sql", "api", "cli"
    ]

    private static func hasTechnicalContext(_ text: String) -> Bool {
        let markers: Set<String> = ["code", "function", "variable", "component", "typescript", "javascript",
                                    "react", "swift", "rust", "database", "repository", "git", "compiler"]
        let words = Set(text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init))
        return !words.isDisjoint(with: developerTerms) || !words.isDisjoint(with: markers)
    }

    private static func isAdjacentTransposition(_ original: String, _ replacement: String) -> Bool {
        let a = Array(original), b = Array(replacement)
        guard a.count == b.count else { return false }
        let changed = a.indices.filter { a[$0] != b[$0] }
        guard changed.count == 2, changed[1] == changed[0] + 1 else { return false }
        return a[changed[0]] == b[changed[1]] && a[changed[1]] == b[changed[0]]
    }

    private static func repeatedKeystrokeCandidates(_ lower: String) -> Set<String> {
        // Repeated letters and repeated endings: outsiide, sentencee, playgroundnd.
        let letters = Array(lower)
        var candidates = Set<String>()
        guard letters.count >= 4 else { return [] }
        for index in 1..<letters.count where letters[index] == letters[index - 1] {
            var shortened = letters
            shortened.remove(at: index)
            candidates.insert(String(shortened))
        }
        if letters.count >= 6 {
            for length in 2...min(3, letters.count / 2) {
                let ending = String(lower.suffix(length))
                let shortened = String(lower.dropLast(length))
                if shortened.hasSuffix(ending) { candidates.insert(shortened) }
            }
        }
        return candidates
    }

    @MainActor
    private static func repeatedKeystrokeCorrection(_ word: String) -> String? {
        let candidates = repeatedKeystrokeCandidates(word.lowercased()).filter { candidate in
            NSSpellChecker.shared.checkSpelling(of: candidate, startingAt: 0, language: "en_GB",
                wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
        if candidates.count == 1, let fixed = candidates.first {
            return preserveCase(original: word, replacement: fixed)
        }
        return nil
    }

    private static func editDistance(_ a: String, _ b: String) -> Int {
        let s = Array(a)
        let t = Array(b)
        let m = s.count
        let n = t.count
        if m == 0 { return n }
        if n == 0 { return m }
        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in 0...m { dp[i][0] = i }
        for j in 0...n { dp[0][j] = j }
        for i in 1...m {
            for j in 1...n {
                let cost = (s[i - 1] == t[j - 1]) ? 0 : 1
                dp[i][j] = min(
                    dp[i - 1][j] + 1,
                    dp[i][j - 1] + 1,
                    dp[i - 1][j - 1] + cost
                )
                if i > 1 && j > 1 && s[i - 1] == t[j - 2] && s[i - 2] == t[j - 1] {
                    dp[i][j] = min(dp[i][j], dp[i - 2][j - 2] + 1)
                }
            }
        }
        return dp[m][n]
    }

    private static func preserveCase(original: String, replacement: String) -> String {
        if original == original.uppercased() && original.count > 1 {
            return replacement.uppercased()
        }
        if let first = original.first, first.isUppercase {
            return replacement.prefix(1).uppercased() + replacement.dropFirst()
        }
        return replacement
    }

    // MARK: - 3. Contextual Synonyms / Thesaurus
    private static let builtInThesaurus: [String: [String]] = [
        "good": ["excellent", "solid", "effective", "strong", "great"],
        "bad": ["suboptimal", "poor", "problematic", "unfavorable", "weak"],
        "fast": ["rapid", "swift", "responsive", "low-latency", "instant"],
        "slow": ["sluggish", "gradual", "delayed", "unresponsive", "laggy"],
        "important": ["critical", "essential", "vital", "key", "significant"],
        "help": ["assist", "support", "guide", "facilitate", "enable"],
        "change": ["modify", "adjust", "update", "refine", "revise"],
        "make": ["create", "build", "generate", "produce", "craft"],
        "use": ["utilize", "leverage", "apply", "employ", "adopt"],
        "show": ["display", "present", "demonstrate", "reveal", "surface"],
        "think": ["believe", "consider", "suspect", "anticipate", "expect"],
        "need": ["require", "depend on", "call for", "warrant", "necessitate"],
        "check": ["verify", "inspect", "review", "confirm", "validate"],
        "fix": ["resolve", "address", "remedy", "correct", "patch"],
        "problem": ["issue", "challenge", "bottleneck", "obstacle", "defect"],
        "start": ["initiate", "launch", "begin", "kick off", "commence"],
        "finish": ["complete", "conclude", "wrap up", "finalize", "accomplish"],
        "happy": ["pleased", "delighted", "glad", "thrilled", "satisfied"],
        "easy": ["straightforward", "simple", "effortless", "intuitive", "seamless"],
        "hard": ["challenging", "complex", "demanding", "intricate", "difficult"],
        "improve": ["enhance", "optimize", "strengthen", "elevate", "boost"],
        "reduce": ["minimize", "decrease", "lower", "curb", "cut"],
        "clear": ["concise", "transparent", "lucid", "unambiguous", "distinct"]
    ]

    public static func lookupSynonyms(for selectedText: String) -> [WordAlternativeItem] {
        let cleaned = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 32 else { return [] }
        let lower = cleaned.lowercased()

        if let matches = builtInThesaurus[lower] {
            return matches.enumerated().map { idx, syn in
                let cased = preserveCase(original: cleaned, replacement: syn)
                return WordAlternativeItem(index: idx + 1, text: cased, label: "Synonym")
            }
        }
        return []
    }

    // MARK: - 4. Word Alternatives for Active Completion
    public static func generateWordAlternatives(
        primarySuggestion: String,
        precedingText: String,
        tone: TonePreset
    ) -> [WordAlternativeItem] {
        let cleanPrimary = primarySuggestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPrimary.isEmpty else { return [] }

        // Alternatives are shown in the Playground. Never surface learned drafts there.
        var candidates: [String] = []
        var previous = precedingText.suffix(48).split(whereSeparator: \.isWhitespace).last?.lowercased() ?? ""
        for token in primarySuggestion.split(whereSeparator: \.isWhitespace) {
            let word = token.trimmingCharacters(in: .punctuationCharacters)
            let key = word.lowercased()
            let followsDeterminer = ["your", "my", "our", "their", "his", "her", "the", "some"].contains(previous)
            previous = key
            guard let synonyms = builtInThesaurus[key], let range = token.range(of: word) else { continue }
            let alternatives = key == "help" && followsDeterminer ? ["support", "assistance"] : synonyms
            for alternative in alternatives.prefix(2) {
                let replacement = preserveCase(original: word, replacement: alternative)
                let text = primarySuggestion.replacingCharacters(in: range, with: replacement)
                if text != primarySuggestion && !candidates.contains(text) { candidates.append(text) }
            }
            if candidates.count >= 3 { break }
        }
        return candidates.prefix(3).enumerated().map { idx, text in
            WordAlternativeItem(index: idx + 1, text: text, label: "Alt \(idx + 1)")
        }
    }

    private static func lastToken(in text: Substring) -> Substring? {
        guard let end = text.lastIndex(where: { !$0.isWhitespace }) else { return nil }
        let start = text[..<end].lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
        return text[start...end]
    }

    public static func matchAbbreviation(in text: String, dictionary: [String: String])
        -> (expansion: String, replacementLength: Int)? {
        guard !dictionary.isEmpty, let token = lastToken(in: text[...]) else { return nil }
        let key = String(token)
        guard let match = dictionary.lazy.filter({ $0.key.caseInsensitiveCompare(key) == .orderedSame })
            .min(by: { $0.key < $1.key }), !match.value.isEmpty else { return nil }
        let trailingSpace = text[token.endIndex...]
        return (match.value + trailingSpace, token.count + trailingSpace.count)
    }

    // MARK: - 5. Slash Commands & Snippets (/date, /time, /sig, /lgtm...)
    public static func matchSlashCommand(
        in precedingText: String,
        customCommands: [String: String],
        recentClips: [String] = []
    ) -> (trigger: String, expansion: String, replacementLength: Int)? {
        guard !precedingText.isEmpty else { return nil }
        let tail = String(precedingText.suffix(24))
        guard let slashIdx = tail.lastIndex(of: "/") else { return nil }

        if slashIdx > tail.startIndex {
            let beforeIdx = tail.index(before: slashIdx)
            if !tail[beforeIdx].isWhitespace && !tail[beforeIdx].isNewline {
                return nil
            }
        }

        let token = String(tail[slashIdx...]).lowercased()
        guard token.count >= 2, !token.dropFirst().contains("/") else { return nil }

        let now = Date()
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .long
        dateFormatter.timeStyle = .none

        let timeFormatter = DateFormatter()
        timeFormatter.dateStyle = .none
        timeFormatter.timeStyle = .short

        let isoFormatter = DateFormatter()
        isoFormatter.dateFormat = "yyyy-MM-dd"

        var allCommands: [String: String] = [
            "/date": dateFormatter.string(from: now),
            "/time": timeFormatter.string(from: now),
            "/iso": isoFormatter.string(from: now)
        ]

        if let c1 = recentClips.first {
            allCommands["/clip"] = c1
        }

        for (k, v) in customCommands {
            let normalizedKey = k.hasPrefix("/") ? k.lowercased() : "/" + k.lowercased()
            allCommands[normalizedKey] = v
        }

        if let exact = allCommands[token] {
            return (token, exact, token.count)
        }

        if let bestMatch = allCommands.keys.sorted().first(where: { $0.hasPrefix(token) }),
           let expansion = allCommands[bestMatch] {
            return (bestMatch, expansion, token.count)
        }

        return nil
    }
}
