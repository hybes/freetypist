import Foundation
import NaturalLanguage
import Combine

public enum PersonalizationStrength: String, CaseIterable, Identifiable, Codable, Sendable {
    case off = "Off"
    case gentle = "Gentle"
    case balanced = "Balanced"
    case strong = "Strong"

    public var id: String { rawValue }

    public var subtitle: String {
        switch self {
        case .off:
            return "Do not adapt suggestions to typing history."
        case .gentle:
            return "A subtle nudge toward how you write."
        case .balanced:
            return "Suggestions lean more clearly toward your style."
        case .strong:
            return "The fullest match to your voice and preferred phrases."
        }
    }

    public var maxFewShotExamples: Int {
        switch self {
        case .off: return 0
        case .gentle: return 2
        case .balanced: return 4
        case .strong: return 6
        }
    }
}

public struct WritingHistoryRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var updatedAt: Date
    public var appBundleIdentifier: String
    public var appName: String
    public var domain: String?
    public var windowTitle: String?
    public var textUpToCursor: String
    public var acceptedCompletion: String?
    public var textLanguage: String
    public var wordCount: Int
    public var wasAcceptedCompletion: Bool
    public var redactedSecretsCount: Int

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        appBundleIdentifier: String,
        appName: String,
        domain: String? = nil,
        windowTitle: String? = nil,
        textUpToCursor: String,
        acceptedCompletion: String? = nil,
        textLanguage: String = "en",
        wordCount: Int = 0,
        wasAcceptedCompletion: Bool = false,
        redactedSecretsCount: Int = 0
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.appBundleIdentifier = appBundleIdentifier
        self.appName = appName
        self.domain = domain
        self.windowTitle = windowTitle
        self.textUpToCursor = textUpToCursor
        self.acceptedCompletion = acceptedCompletion
        self.textLanguage = textLanguage
        self.wordCount = wordCount > 0 ? wordCount : textUpToCursor.split(whereSeparator: \.isWhitespace).count
        self.wasAcceptedCompletion = wasAcceptedCompletion
        self.redactedSecretsCount = redactedSecretsCount
    }
}

public struct LearnedPhraseStat: Identifiable, Codable, Equatable, Sendable {
    public var id: String { prefix + " → " + continuation }
    public let prefix: String
    public let continuation: String
    public var frequency: Int
    public var lastUsed: Date
    public var appName: String
}

/// Constant Learning Engine & Typing History Repository (replicates Cotypist's TrainingDataCollector + Booster)
public final class LearningEngine: ObservableObject, @unchecked Sendable {
    public static let shared = LearningEngine()

    @Published public private(set) var historyRecords: [WritingHistoryRecord] = []
    @Published public private(set) var learnedPhrases: [LearnedPhraseStat] = []
    @Published public private(set) var vocabularyCounts: [String: Int] = [:]
    @Published public private(set) var totalLearnedTokens: Int = 0

    @Published public private(set) var persistenceFailed = false

    // Fast in-memory N-gram map: lowercased 2..4 word prefix -> [continuation: score]
    private var ngramMap: [String: [String: Int]] = [:]
    // Positions increase as new records arrive. Inserting at the front of
    // history therefore doesn't renumber every existing posting.
    private var samplesByKeyword: [String: Set<Int>] = [:]
    private var newestPosition = -1
    private var vocabularyByStem: [String: Set<String>] = [:]
    private var exclusionsObserver: AnyCancellable?
    private let settings: AppSettings
    private let writer = DispatchQueue(label: "com.freetypist.history", qos: .utility)

    private let lock = NSLock()
    private var saveWorkItem: DispatchWorkItem?
    private var unreadableHistory = false
    private let maxHistoryRecords = 1500

    private let storageURL: URL

    init(storageURL: URL? = nil, settings: AppSettings = .shared) {
        self.settings = settings
        self.storageURL = storageURL ?? AppStorage.directory.appendingPathComponent("writing_history_v2.json")
        loadFromDisk()
        exclusionsObserver = settings.$appRules.map { rules in
            Set(rules.filter { $0.isExcluded || $0.stopRecordingWriting }.map { $0.bundleIdentifier.lowercased() })
        }.removeDuplicates().sink { [weak self] excluded in
            self?.rebuildIndices(excluding: excluded)
        }
    }

    // MARK: - Language Detection
    public static func detectLanguage(for text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8 else { return "en" }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        return recognizer.dominantLanguage?.rawValue ?? "en"
    }

    // MARK: - Recording & Constant Learning
    private func mayRecord(in bundleId: String, windowTitle: String?) -> Bool {
        settings.isEnabled && settings.recordWritingForPersonalization && !settings.playgroundOnly
            && !bundleId.isEmpty && bundleId != "com.freetypist.playground"
            && !settings.isAppExcluded(bundleIdentifier: bundleId)
            && !settings.isAppRecordingExcluded(bundleIdentifier: bundleId)
            && !SecretSanitizer.isPrivateWindow(windowTitle)
    }

    public func recordAcceptedCompletion(
        precedingText: String,
        acceptedText: String,
        appName: String,
        bundleId: String?,
        domain: String? = nil,
        windowTitle: String? = nil
    ) {
        guard let bundleId, mayRecord(in: bundleId, windowTitle: windowTitle),
              !acceptedText.isEmpty else { return }
        // Check across the cursor and before truncation. A token can straddle either boundary.
        let preceding = String(precedingText.suffix(400))
        guard !SecretSanitizer.containsSecrets(String(precedingText.suffix(4096)) + acceptedText) else { return }
        let combined = preceding + acceptedText
        let record = WritingHistoryRecord(
            appBundleIdentifier: bundleId, appName: appName,
            textUpToCursor: preceding, acceptedCompletion: acceptedText,
            textLanguage: Self.detectLanguage(for: combined),
            wordCount: combined.split(whereSeparator: \.isWhitespace).count,
            wasAcceptedCompletion: true
        )
        lock.lock()
        // Keep adjacent word accepts together, without retaining the window title or URL.
        if var previous = historyRecords.first, previous.wasAcceptedCompletion,
           previous.appBundleIdentifier == bundleId,
           Date().timeIntervalSince(previous.updatedAt) < 8.0,
           previous.textUpToCursor + (previous.acceptedCompletion ?? "") == preceding {
            previous.acceptedCompletion = (previous.acceptedCompletion ?? "") + acceptedText
            previous.updatedAt = Date()
            previous.wordCount = record.wordCount
            removeSample(historyRecords[0], at: newestPosition)
            historyRecords[0] = previous
            indexSample(previous, at: newestPosition)
        } else {
            insertRecord(record)
        }
        lock.unlock()

        learnFromText(combined, appName: appName, weight: 3)
        learnExplicitTransition(preceding: preceding, continuation: acceptedText, appName: appName, weight: 4)
        scheduleSave()
    }

    public func recordPassiveTyping(
        text: String,
        appName: String,
        bundleId: String?,
        domain: String? = nil,
        windowTitle: String? = nil
    ) {
        guard settings.recordUnacceptedWriting, let bundleId,
              mayRecord(in: bundleId, windowTitle: windowTitle) else { return }
        let trimmed = String(text.suffix(4096)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last, ".!?".contains(last), trimmed.count >= 24,
              !SecretSanitizer.containsSecrets(trimmed) else { return }
        let sample = String(trimmed.suffix(400))
        let record = WritingHistoryRecord(
            appBundleIdentifier: bundleId, appName: appName, textUpToCursor: sample,
            textLanguage: Self.detectLanguage(for: sample)
        )

        lock.lock()
        if let latest = historyRecords.first, latest.appBundleIdentifier == bundleId,
           sample == String((latest.textUpToCursor + (latest.acceptedCompletion ?? ""))
                .trimmingCharacters(in: .whitespacesAndNewlines).suffix(400)) {
            lock.unlock()
            return
        }
        insertRecord(record)
        lock.unlock()
        learnFromText(sample, appName: appName, weight: 1)
        scheduleSave()
    }

    // Called with the history lock held.
    private func insertRecord(_ record: WritingHistoryRecord) {
        historyRecords.insert(record, at: 0)
        newestPosition += 1
        indexSample(record, at: newestPosition)
        while historyRecords.count > maxHistoryRecords {
            let oldest = historyRecords.removeLast()
            removeSample(oldest, at: newestPosition - historyRecords.count)
        }
    }

    private func indexSample(_ record: WritingHistoryRecord, at position: Int) {
        for word in Self.keywords(record.textUpToCursor + (record.acceptedCompletion ?? "")) {
            samplesByKeyword[word, default: []].insert(position)
        }
    }

    private func removeSample(_ record: WritingHistoryRecord, at position: Int) {
        for word in Self.keywords(record.textUpToCursor + (record.acceptedCompletion ?? "")) {
            samplesByKeyword[word]?.remove(position)
            if samplesByKeyword[word]?.isEmpty == true { samplesByKeyword[word] = nil }
        }
    }

    public func trainOnCustomCorpus(_ rawCorpus: String, appName: String = "Style Training") {
        let sentences = SecretSanitizer.sanitize(rawCorpus).sanitized
            .components(separatedBy: CharacterSet(charactersIn: ".\n!?"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 12 }

        for finalSentence in sentences where !finalSentence.contains("[REDACTED]") {
            let lang = Self.detectLanguage(for: finalSentence)
            let record = WritingHistoryRecord(
                appBundleIdentifier: "com.freetypist.training",
                appName: appName,
                domain: nil,
                windowTitle: "Manual Corpus Training",
                textUpToCursor: finalSentence + ".",
                acceptedCompletion: nil,
                textLanguage: lang,
                wordCount: finalSentence.split(whereSeparator: \.isWhitespace).count,
                wasAcceptedCompletion: true,
                redactedSecretsCount: 0
            )
            lock.lock()
            insertRecord(record)
            lock.unlock()

            learnFromText(finalSentence, appName: appName, weight: 4)
            let words = finalSentence.split(whereSeparator: \.isWhitespace).map(String.init)
            if words.count >= 5 {
                let prefix = words.prefix(3).joined(separator: " ")
                let cont = words.dropFirst(3).prefix(5).joined(separator: " ")
                learnExplicitTransition(preceding: prefix + " ", continuation: cont, appName: appName, weight: 4)
            }
        }
        scheduleSave()
    }

    // MARK: - N-Gram & Vocabulary Extraction
    private func learnExplicitTransition(preceding: String, continuation: String, appName: String, weight: Int) {
        // A suffix accepted mid-word ("docum" + "ent") belongs to the
        // vocabulary, never to a prediction for a separate next word.
        if preceding.last?.isLetter == true && continuation.first?.isLetter == true { return }
        let cleanCont = continuation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanCont.count >= 3 else { return }

        let words = preceding
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map(String.init)

        guard words.count >= 2 else { return }

        lock.lock()
        for n in 2...min(4, words.count) {
            let prefixKey = words.suffix(n).joined(separator: " ").lowercased()
            ngramMap[prefixKey, default: [:]][cleanCont, default: 0] += weight
        }

        let displayPrefix = words.suffix(min(3, words.count)).joined(separator: " ")
        if let idx = learnedPhrases.firstIndex(where: {
            $0.prefix.lowercased() == displayPrefix.lowercased() &&
            $0.continuation.lowercased() == cleanCont.lowercased()
        }) {
            learnedPhrases[idx].frequency += weight
            learnedPhrases[idx].lastUsed = Date()
        } else {
            learnedPhrases.append(
                LearnedPhraseStat(
                    prefix: displayPrefix,
                    continuation: cleanCont,
                    frequency: weight,
                    lastUsed: Date(),
                    appName: appName
                )
            )
        }
        learnedPhrases.sort { $0.frequency > $1.frequency }
        if learnedPhrases.count > 200 {
            learnedPhrases = Array(learnedPhrases.prefix(200))
        }
        lock.unlock()
    }

    private func learnFromText(_ text: String, appName: String, weight: Int) {
        let tokens = text
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .map { String($0) }
        guard tokens.count >= 3 else { return }

        lock.lock()
        totalLearnedTokens += tokens.count

        for token in tokens {
            let cleanWord = token.trimmingCharacters(in: .punctuationCharacters)
            if cleanWord.count >= 4 {
                let stem = String(cleanWord.lowercased().prefix(3))
                vocabularyByStem[stem, default: []].insert(cleanWord)
                vocabularyCounts[cleanWord, default: 0] += weight
            }
        }

        // Build sliding 2-gram and 3-gram -> next 2..4 words
        for i in 0..<(tokens.count - 2) {
            let bigram = "\(tokens[i]) \(tokens[i + 1])".lowercased()
            let contEnd = min(tokens.count, i + 5)
            let continuation = tokens[(i + 2)..<contEnd].joined(separator: " ")
            if continuation.count >= 3 {
                ngramMap[bigram, default: [:]][continuation, default: 0] += weight
            }

            if i + 2 < tokens.count - 1 {
                let trigram = "\(tokens[i]) \(tokens[i + 1]) \(tokens[i + 2])".lowercased()
                let tEnd = min(tokens.count, i + 6)
                let tCont = tokens[(i + 3)..<tEnd].joined(separator: " ")
                if tCont.count >= 3 {
                    ngramMap[trigram, default: [:]][tCont, default: 0] += weight
                }
            }
        }

        lock.unlock()
    }

    // MARK: - Fast Querying for Predictions & Prompt Few-Shot RAG
    public func predictFromLearnedHistory(precedingText: String, strength: PersonalizationStrength) -> String? {
        guard strength != .off, settings.personalizationStrength != .off,
              lock.withLock({ !ngramMap.isEmpty || !vocabularyByStem.isEmpty }) else { return nil }
        let trimmed = precedingText.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
        guard !words.isEmpty else { return nil }

        let minScore: Int
        switch strength {
        case .off: return nil
        case .gentle: minScore = 4
        case .balanced: minScore = 3
        case .strong: minScore = 2
        }

        // Two common words are not enough evidence to reuse an old sentence.
        if words.count >= 3 {
            for n in stride(from: min(4, words.count), through: 3, by: -1) {
                let key = words.suffix(n).joined(separator: " ").lowercased()
                let matches = lock.withLock { ngramMap[key] }
                guard let matches, let best = matches.max(by: { $0.value < $1.value }),
                      best.value >= minScore else { continue }
                guard !matches.contains(where: { $0.key != best.key && $0.value == best.value }),
                      !precedingText.lowercased().contains(best.key.lowercased()) else { return nil }
                return precedingText.last?.isWhitespace == true ? best.key : " " + best.key
            }
        }

        // 2. If typing mid-word (at Strong or Balanced strength), check learned personal vocabulary
        if (strength == .strong || strength == .balanced),
           let lastChar = precedingText.last, lastChar.isLetter,
           let currentStem = words.last, currentStem.count >= 4 {
            let lowerStem = currentStem.lowercased()
            let matches = lock.withLock {
                (vocabularyByStem[String(lowerStem.prefix(3))] ?? []).compactMap { word -> (String, Int)? in
                    guard let count = vocabularyCounts[word], count >= minScore,
                          word.lowercased().hasPrefix(lowerStem), word.count > currentStem.count + 1,
                          word.allSatisfy(\.isLetter) else { return nil }
                    return (word, count)
                }
            }
            if let best = matches.max(by: { $0.1 < $1.1 }),
               !matches.contains(where: { $0.0 != best.0 && $0.1 == best.1 }),
               OfflinePredictor.canExtendStem(currentStem) {
                return String(best.0.dropFirst(currentStem.count))
            }
        }

        return nil
    }

    private static func keywords(_ text: String) -> Set<String> {
        // Index just the part that the model will see.
        PromptBuilder.contextWords(in: String(text.trimmingCharacters(in: .whitespacesAndNewlines).suffix(120)))
    }

    public func relevantWritingSamples(
        for precedingText: String,
        appBundleId: String?,
        domain: String?,
        strength: PersonalizationStrength
    ) -> [String] {
        let limit = strength.maxFewShotExamples
        guard limit > 0, settings.personalizationStrength != .off,
              settings.canUseWritingHistory(in: appBundleId) else { return [] }
        let draft = String(precedingText.suffix(700)).trimmingCharacters(in: .whitespacesAndNewlines)
        let queryWords = PromptBuilder.contextWords(in: PromptBuilder.currentTopic(in: precedingText))
        guard queryWords.count >= 2 else { return [] }

        lock.lock()
        let snapshot = historyRecords
        let newest = newestPosition
        let postings = queryWords.compactMap { samplesByKeyword[$0] }
        lock.unlock()

        guard postings.count >= 2 else { return [] }
        var matches = [Int](repeating: 0, count: snapshot.count)
        for positions in postings {
            for position in positions { matches[newest - position] += 1 }
        }

        // Visit newest first to preserve ties. Only inspect the text of
        // candidates that can still enter the requested two to six samples.
        var best: [(text: String, score: Int)] = []
        for index in matches.indices where matches[index] >= 2 {
            let rec = snapshot[index]
            var score = matches[index] * 2
            if rec.appBundleIdentifier == appBundleId { score += 5 }
            if let domain, !domain.isEmpty, rec.domain == domain { score += 6 }
            if rec.wasAcceptedCompletion { score += 3 }
            if best.count == limit, score <= best[limit - 1].score { continue }
            let full = (rec.textUpToCursor + (rec.acceptedCompletion ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
            guard full.count >= 20, !full.hasPrefix(draft), !draft.contains(full) else { continue }
            let insertion = best.firstIndex { $0.score < score } ?? best.endIndex
            best.insert((full, score), at: insertion)
            if best.count > limit { best.removeLast() }
        }
        return best.map(\.text)
    }

    // MARK: - Management & Filtering
    public func countByApp() -> [(appName: String, bundleId: String, count: Int)] {
        lock.lock()
        let snapshot = historyRecords
        lock.unlock()

        var grouped: [String: (name: String, count: Int)] = [:]
        for r in snapshot {
            let cur = grouped[r.appBundleIdentifier] ?? (r.appName, 0)
            grouped[r.appBundleIdentifier] = (cur.name, cur.count + 1)
        }
        return grouped.map { (appName: $0.value.name, bundleId: $0.key, count: $0.value.count) }
            .sorted { $0.count > $1.count }
    }

    public func deleteRecord(id: UUID) {
        rebuildIndices(removing: { $0.id == id })
        CompletionLRUCache.shared.clear()
        saveImmediately()
    }

    public func deleteRecords(forAppBundleId bundleId: String) {
        rebuildIndices(removing: { $0.appBundleIdentifier == bundleId })
        CompletionLRUCache.shared.clear()
        saveImmediately()
    }

    public func importMigratedRecords(_ records: [WritingHistoryRecord]) -> (recordsAdded: Int, phrasesLearned: Int, vocabAdded: Int) {
        guard !records.isEmpty else { return (0, 0, 0) }
        let initialPhraseCount = learnedPhrases.count
        let initialVocabCount = vocabularyCounts.count

        lock.lock()
        func recordKey(_ record: WritingHistoryRecord) -> String {
            record.appBundleIdentifier + "|" + (record.textUpToCursor + (record.acceptedCompletion ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var existingTexts = Set(historyRecords.map(recordKey))
        var newlyAdded: [WritingHistoryRecord] = []

        for source in records {
            guard !settings.isAppRecordingExcluded(bundleIdentifier: source.appBundleIdentifier),
                  Self.canIndex(source) else { continue }
            var rec = source
            rec.windowTitle = nil
            rec.domain = nil
            let key = recordKey(rec)
            guard rec.textUpToCursor.count >= 8, !existingTexts.contains(key) else { continue }
            existingTexts.insert(key)
            historyRecords.append(rec)
            newlyAdded.append(rec)
        }

        historyRecords.sort { $0.updatedAt > $1.updatedAt }
        if historyRecords.count > maxHistoryRecords {
            historyRecords = Array(historyRecords.prefix(maxHistoryRecords))
        }
        let retainedIDs = Set(historyRecords.map(\.id))
        newlyAdded.removeAll { !retainedIDs.contains($0.id) }
        rebuildSampleIndex()
        lock.unlock()

        for rec in newlyAdded {
            let full = rec.textUpToCursor + (rec.acceptedCompletion ?? "")
            learnFromText(full, appName: rec.appName, weight: rec.wasAcceptedCompletion ? 3 : 2)
            if let accepted = rec.acceptedCompletion, !accepted.isEmpty {
                learnExplicitTransition(preceding: rec.textUpToCursor, continuation: accepted, appName: rec.appName, weight: 4)
            } else {
                // Also extract natural clause transitions from Cotypist's textUpToCursor
                let words = rec.textUpToCursor.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
                if words.count >= 5 {
                    let prefix = words.prefix(3).joined(separator: " ")
                    let cont = words.dropFirst(3).prefix(5).joined(separator: " ")
                    learnExplicitTransition(preceding: prefix + " ", continuation: cont, appName: rec.appName, weight: 3)
                }
            }
        }

        saveImmediately()
        let phrasesDelta = max(0, learnedPhrases.count - initialPhraseCount)
        let vocabDelta = max(0, vocabularyCounts.count - initialVocabCount)
        return (newlyAdded.count, phrasesDelta, vocabDelta)
    }

    public func eraseAllHistory() {
        lock.lock()
        unreadableHistory = false
        historyRecords.removeAll()
        learnedPhrases.removeAll()
        vocabularyCounts.removeAll()
        ngramMap.removeAll()
        vocabularyByStem.removeAll()
        samplesByKeyword.removeAll()
        newestPosition = -1
        totalLearnedTokens = 0
        lock.unlock()
        CompletionLRUCache.shared.clear()
        saveImmediately()
    }

    // MARK: - Persistence
    private static func canIndex(_ record: WritingHistoryRecord) -> Bool {
        record.appBundleIdentifier != "com.freetypist.playground"
            && !SecretSanitizer.isPrivateWindow(record.windowTitle)
            && !SecretSanitizer.containsSecrets(record.textUpToCursor + (record.acceptedCompletion ?? ""))
    }

    // Bulk imports and deletions can reorder history. Replace the index
    // while holding the history lock so a lookup always sees matching rows.
    @discardableResult
    private func rebuildSampleIndex(excluding excluded: Set<String>? = nil) -> [WritingHistoryRecord] {
        samplesByKeyword.removeAll(keepingCapacity: true)
        newestPosition = historyRecords.count - 1
        var eligible: [WritingHistoryRecord] = []
        for (position, rec) in historyRecords.reversed().enumerated() {
            let skip = excluded?.contains(rec.appBundleIdentifier.lowercased())
                ?? settings.isAppRecordingExcluded(bundleIdentifier: rec.appBundleIdentifier)
            guard !skip, Self.canIndex(rec) else { continue }
            indexSample(rec, at: position)
            eligible.append(rec)
        }
        return eligible
    }

    private func rebuildIndices(excluding excluded: Set<String>? = nil,
                                removing predicate: ((WritingHistoryRecord) -> Bool)? = nil) {
        lock.lock()
        if let predicate { historyRecords.removeAll(where: predicate) }
        ngramMap.removeAll()
        learnedPhrases.removeAll()
        vocabularyByStem.removeAll()
        vocabularyCounts.removeAll()
        totalLearnedTokens = 0
        let snapshot = rebuildSampleIndex(excluding: excluded)
        lock.unlock()

        for rec in snapshot {
            let full = rec.textUpToCursor + (rec.acceptedCompletion ?? "")
            learnFromText(full, appName: rec.appName, weight: rec.wasAcceptedCompletion ? 2 : 1)
            if let accepted = rec.acceptedCompletion, !accepted.isEmpty {
                learnExplicitTransition(preceding: rec.textUpToCursor, continuation: accepted, appName: rec.appName, weight: 3)
            }
        }
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let success = self.saveToDisk()
            DispatchQueue.main.async { [weak self] in
                // A synchronous save may already have superseded this result.
                guard let self, self.saveWorkItem != nil else { return }
                self.persistenceFailed = !success
            }
        }
        saveWorkItem = item
        writer.asyncAfter(deadline: .now() + 1.5, execute: item)
    }

    func flushPendingWrites() {
        if saveWorkItem != nil { saveImmediately() }
    }

    // A deletion must wait for any earlier write and reach disk before a relaunch.
    private func saveImmediately() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        persistenceFailed = !writer.sync { saveToDisk() }
    }

    private func saveToDisk() -> Bool {
        guard let snapshot = lock.withLock({ unreadableHistory ? nil : historyRecords }) else { return false }
        do {
            try AppStorage.writePrivateJSON(snapshot, to: storageURL)
            return true
        } catch {
            return false
        }
    }

    private func loadFromDisk() {
        guard FileManager.default.fileExists(atPath: storageURL.path) else { return }
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([WritingHistoryRecord].self, from: data) else {
            // Never replace a damaged or newer-format history with a new, empty one.
            unreadableHistory = true
            persistenceFailed = true
            return
        }
        self.historyRecords = decoded
    }

}
