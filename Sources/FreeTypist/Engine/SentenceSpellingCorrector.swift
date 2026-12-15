import AppKit
import CryptoKit

struct SentenceSpellingCorrection {
    let edit: TextReplacement
    let count: Int
    let wordEdits: [TextReplacement]

    var spellingPairs: [(String, String)] {
        wordEdits.map { (($0.original.text as NSString).substring(with: $0.range), $0.insertion) }
    }

    var suggestionText: String {
        if count == 1, let (word, correction) = spellingPairs.first {
            return "\(word) → \(correction) · Tab"
        }
        return "Fix \(count) spelling mistakes · Tab"
    }

    /// Preserve the tail when applying a correction through the Playground's native undo path.
    var trailingInsertion: String {
        (edit.result.text as NSString).substring(with: NSRange(
            location: edit.range.location, length: edit.result.selection.location - edit.range.location))
    }
    var trailingLength: Int {
        (edit.original.text as NSString).substring(with: NSRange(
            location: edit.range.location, length: edit.original.selection.location - edit.range.location)).count
    }
}

/// Checks the current paragraph only, preserving wording, punctuation and whitespace.
/// No model or network request is involved in a paragraph spelling check.
@MainActor
enum SentenceSpellingCorrector {
    private static let words = try! NSRegularExpression(pattern: #"\p{L}[\p{L}\p{M}]*(?:['’][\p{L}\p{M}]+)*"#)
    // Only try the email and path alternatives at the start of a token
    // or after the previous match (\G). Trying every suffix is quadratic.
    private static let protectedText = try! NSRegularExpression(pattern:
        #"`[^`]*(?:`|$)|(?:https?://|www\.)\S+|"# +
        #"(?:\G|(?<!\S))(?:\S+@\S+|\S*[/_:=#\\]\S*)|"# +
        #"\b\S+\.\p{L}{2,}\b|\b\S*\d\S*\b"#)

    // A new character in an unfinished word leaves the completed prefix
    // unchanged. Reuse only offsets, never a draft or a correction decision.
    private struct Scan {
        let digest: SHA256.Digest
        let words: [NSRange]
        let protected: [NSRange]
    }
    private static var lastScan: Scan?

    private static func scan(_ paragraph: String) -> Scan {
        let digest = SHA256.hash(data: Data(paragraph.utf8))
        if let lastScan, lastScan.digest == digest { return lastScan }
        let range = NSRange(location: 0, length: paragraph.utf16.count)
        let result = Scan(digest: digest, words: words.matches(in: paragraph, range: range).map(\.range),
                          protected: protectedText.matches(in: paragraph, range: range).map(\.range))
        lastScan = result
        return result
    }

    enum WordTarget { case atCaret, recent }

    /// A click targets just that word. While typing, look back over a short,
    /// stable prefix so the dictionary cache survives each new keystroke.
    static func wordCorrection(in snapshot: TextInputSnapshot, target: WordTarget = .atCaret,
                               ignoredWords: Set<String> = [],
                               feedback: [String: SpellingFeedback] = [:],
                               ignoredRanges: [NSRange] = []) -> TextReplacement? {
        guard snapshot.isValid else { return nil }
        let text = snapshot.text as NSString
        let paragraphRange = text.paragraphRange(for: snapshot.selection)
        guard paragraphRange.length <= 2_000 else { return nil }
        var paragraph = text.substring(with: paragraphRange)
        let selection = NSRange(location: snapshot.selection.location - paragraphRange.location,
                                length: snapshot.selection.length)
        if target == .recent {
            guard selection.length == 0,
                  paragraph.prefix(while: { !$0.isNewline }).utf16.count == selection.location,
                  let boundary = paragraph.lastIndex(where: { $0.isWhitespace && !$0.isNewline }) else { return nil }
            paragraph = String(paragraph[..<boundary])
        }
        let tokens = scan(paragraph)
        let candidates: [NSRange]
        switch target {
        case .atCaret:
            candidates = tokens.words.filter {
                if selection.length > 0 { return $0 == selection }
                return selection.location >= $0.location && selection.location <= NSMaxRange($0)
            }
        case .recent:
            candidates = tokens.words.suffix(8).reversed()
        }
        for match in candidates {
            let absoluteRange = NSRange(location: paragraphRange.location + match.location, length: match.length)
            guard !tokens.protected.contains(where: { NSIntersectionRange($0, match).length > 0 }),
                  !ignoredRanges.contains(where: { NSIntersectionRange($0, absoluteRange).length > 0 }) else { continue }
            let word = (paragraph as NSString).substring(with: match)
            guard let fixed = SmartWritingFeatures.completedWordCorrection(word, ignoredWords: ignoredWords,
                feedback: feedback, context: paragraph, wordRange: match), fixed != word else { continue }
            let caret = target == .recent ? snapshot.selection.location + fixed.utf16.count - match.length : nil
            return TextReplacement(original: snapshot, range: absoluteRange, insertion: fixed, caret: caret)
        }
        return nil
    }

    static func correction(in snapshot: TextInputSnapshot, ignoredWords: Set<String> = [],
                           feedback: [String: SpellingFeedback] = [:],
                           ignoredRanges: [NSRange] = []) -> SentenceSpellingCorrection? {
        guard snapshot.isValid, snapshot.selection.length == 0 else { return nil }
        let context = snapshot.context
        // Leave text after the cursor untouched.
        guard context.followingText.isEmpty || context.followingText.first?.isNewline == true else { return nil }
        let prefix = context.precedingText
        let start = prefix.lastIndex(where: \.isNewline).map { prefix.index(after: $0) } ?? prefix.startIndex
        let paragraph = String(prefix[start...])
        guard !paragraph.isEmpty, paragraph.utf16.count <= 2_000 else { return nil }
        let offset = snapshot.selection.location - paragraph.utf16.count
        let tokens = scan(paragraph)
        let nsText = paragraph as NSString
        var changes: [(NSRange, String)] = []
        for match in tokens.words {
            guard !tokens.protected.contains(where: { NSIntersectionRange($0, match).length > 0 }) else { continue }
            let absoluteRange = NSRange(location: offset + match.location, length: match.length)
            guard !ignoredRanges.contains(where: { NSIntersectionRange($0, absoluteRange).length > 0 }) else { continue }
            let word = nsText.substring(with: match)
            guard let fixed = SmartWritingFeatures.completedWordCorrection(word, ignoredWords: ignoredWords, feedback: feedback,
                context: paragraph, wordRange: match), fixed != word else { continue }
            changes.append((match, fixed))
        }
        guard let first = changes.first, let last = changes.last else { return nil }
        let span = NSRange(location: first.0.location, length: NSMaxRange(last.0) - first.0.location)
        var replacement = nsText.substring(with: span)
        for (wordRange, fixed) in changes.reversed() {
            replacement = (replacement as NSString).replacingCharacters(
                in: NSRange(location: wordRange.location - span.location, length: wordRange.length), with: fixed)
        }
        let newCaret = snapshot.selection.location + replacement.utf16.count - span.length
        guard let edit = TextReplacement(original: snapshot,
            range: NSRange(location: offset + span.location, length: span.length),
            insertion: replacement, caret: newCaret) else { return nil }
        // Controls such as Electron may expose selection but no AX text setter.
        // Replace individual words from right to left so each Unicode insertion
        // is atomic and earlier ranges remain valid.
        var wordEdits: [TextReplacement] = []
        var current = snapshot
        for (range, fixed) in changes.reversed() {
            guard let wordEdit = TextReplacement(original: current,
                range: NSRange(location: offset + range.location, length: range.length),
                insertion: fixed, caret: current.selection.location + fixed.utf16.count - range.length) else { return nil }
            wordEdits.append(wordEdit)
            current = wordEdit.result
        }
        return SentenceSpellingCorrection(edit: edit, count: changes.count, wordEdits: wordEdits)
    }
}
