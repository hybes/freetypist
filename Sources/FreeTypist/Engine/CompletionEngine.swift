import Cocoa
import Foundation
import Combine

@MainActor
public final class CompletionEngine: ObservableObject {
    public static let shared = CompletionEngine()

    @Published public var currentSuggestion: CompletionItem?
    @Published public var activeAutocorrect: AutocorrectSuggestion?
    @Published var paragraphSpellingSuggestion: SentenceSpellingCorrection?
    @Published public var activeEmojiCandidates: [EmojiCandidate] = []
    @Published public var activeWordAlternatives: [WordAlternativeItem] = []
    @Published public var activeSynonyms: [WordAlternativeItem] = []
    @Published public var activeSlashCommand: (trigger: String, expansion: String, replacementLength: Int)?
    @Published public var isGenerating: Bool = false
    @Published public var lastLatencyMs: Int = 0
    @Published public var lastError: String?

    private var activeTask: Task<Void, Never>?
    // The provider streams cumulative text relative to the original draft.
    private var typedDuringPrediction = ""
    private var lastRequestedText: String = ""
    private var lastAppName: String = "App"
    private var lastBundleId: String?
    private var lastDomain: String?
    private var lastWindowTitle: String?

    private let settings: AppSettings
    private let stats: StatsManager
    private let learning: LearningEngine
    private let providerOverride: (any ModelProvider)?
    private var requestID = UUID()
    private var lastFollowingText = ""
    private var lastSelectedText = ""
    var hasTextAfterCaret: Bool {
        lastFollowingText.first.map { !$0.isNewline } ?? false
    }
    private var settingsObserver: AnyCancellable?
    private var modelObserver: AnyCancellable?
    private var spellingWordsObserver: AnyCancellable?
    private var spellingResetObserver: AnyCancellable?

    private struct DismissedSuggestion {
        let text: String
        let selection: NSRange
        let bundleId: String?
        let domain: String?
        let windowTitle: String?
        let spellingRanges: [NSRange]
        let singleWord: Bool
    }
    // Session-only rejection context. Never save drafts as spelling preferences.
    private var dismissedSuggestions: [DismissedSuggestion] = []

    init(settings: AppSettings = .shared, stats: StatsManager = .shared,
         learning: LearningEngine = .shared, provider: (any ModelProvider)? = nil) {
        self.settings = settings
        self.stats = stats
        self.learning = learning
        self.providerOverride = provider
        settingsObserver = settings.objectWillChange
            .sink { [weak self] in
                self?.dismiss()
                CompletionLRUCache.shared.clear()
            }
        spellingWordsObserver = settings.$rememberedSpellings.dropFirst().sink { [weak self] _ in
            self?.dismissedSuggestions.removeAll()
        }
        spellingResetObserver = settings.$spellingFeedback.dropFirst().filter(\.isEmpty).sink { [weak self] _ in
            self?.dismissedSuggestions.removeAll()
        }
        modelObserver = LocalModelManager.shared.$selectedModel.dropFirst().sink { [weak self] _ in
            self?.dismiss()
        }
    }

    public func onTextSelectionChanged(selectedText: String) {
        guard settings.isEnabled && settings.enableContextualSynonyms else {
            activeSynonyms = []
            return
        }
        let syns = SmartWritingFeatures.lookupSynonyms(for: selectedText)
        self.activeSynonyms = syns
    }

    public func onTextContextChanged(
        precedingText: String,
        followingText: String = "",
        selectedText: String = "",
        appName: String = "App",
        bundleId: String? = nil,
        domain: String? = nil,
        windowTitle: String? = nil,
        caretMoved: Bool = false,
        force: Bool = false,
        inputTime: ContinuousClock.Instant = .now
    ) {
        guard settings.isEnabled, !settings.isAppExcluded(bundleIdentifier: bundleId),
              !SecretSanitizer.isPrivateWindow(windowTitle) else {
            dismiss()
            return
        }

        let sameField = lastBundleId == bundleId && lastWindowTitle == windowTitle
            && lastDomain == domain && lastAppName == appName
        let sameEnvironment = sameField && lastFollowingText == followingText
        if sameEnvironment, !force, !caretMoved, selectedText == lastSelectedText,
           precedingText == lastRequestedText, activeTask != nil || currentSuggestion != nil {
            return
        }

        let fullText = precedingText + selectedText + followingText
        let revisitingText = caretMoved || (sameField &&
            (precedingText != lastRequestedText || selectedText != lastSelectedText)
            && fullText.utf8.count == lastRequestedText.utf8.count + lastSelectedText.utf8.count + lastFollowingText.utf8.count
            && fullText == lastRequestedText + lastSelectedText + lastFollowingText
        )
        let canContinue = sameEnvironment && !force && !revisitingText && selectedText.isEmpty
            && lastSelectedText.isEmpty && precedingText.last?.isNewline != true
        let previousTypo = canContinue ? activeAutocorrect : nil
        let advance = canContinue ? matchingPrediction(for: precedingText) : nil
        if advance == nil { dismiss() }
        if !activeWordAlternatives.isEmpty { activeWordAlternatives = [] }
        if lastLatencyMs != 0 { lastLatencyMs = 0 }
        lastAppName = appName
        lastBundleId = bundleId
        lastDomain = domain
        lastWindowTitle = windowTitle
        lastFollowingText = followingText
        lastSelectedText = selectedText
        lastRequestedText = precedingText

        let snapshot = TextInputSnapshot(identity: 0, text: fullText,
            selection: NSRange(location: precedingText.utf16.count, length: selectedText.utf16.count))
        if force || fullText.isEmpty {
            dismissedSuggestions.removeAll(where: isCurrentEnvironment)
        } else if dismissedSuggestions.contains(where: {
            isCurrentEnvironment($0) && $0.text == fullText
                && $0.selection == snapshot.selection && !(revisitingText && $0.singleWord)
        }) {
            dismiss()
            return
        }

        let lastCharacter = precedingText.last(where: { !$0.isWhitespace })
        if offerLocalEdit(in: snapshot, previousTypo: previousTypo, bundleId: bundleId,
                          revisitingText: revisitingText, force: force, lastCharacter: lastCharacter) {
            // A spelling fix or snippet always takes priority, even if the word
            // the writer typed happened to match an in-flight prediction.
            if advance != nil { cancelPrediction() }
            return
        }

        // Battery and mid-line settings control predictions, not spelling fixes.
        if SystemResourceMonitor.shared.isOnBatteryPower && settings.batteryOnlyOnDemand && !force {
            dismiss()
            return
        }
        let hasSameLineFollowingText = !followingText.prefix(while: { !$0.isNewline })
            .trimmingCharacters(in: .whitespaces).isEmpty
        if hasSameLineFollowingText && !force,
           !settings.enableMidLineCompletions || settings.rule(for: bundleId)?.disableMidLineCompletions == true {
            dismiss()
            return
        }

        if !force, precedingText.last?.isNewline == true {
            let id = requestID
            let delay = max(0, settings.debounceMs)
            activeTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, self.requestID == id else { return }
                learning.recordPassiveTyping(text: precedingText, appName: appName, bundleId: bundleId,
                                             domain: domain, windowTitle: windowTitle)
                activeTask = nil
            }
            return
        }
        let minimum = max(0, settings.minTriggerCharacters)
        if !force, lastCharacter == nil || precedingText.prefix(minimum).count < minimum {
            dismiss()
            return
        }

        if let advance {
            if isGenerating { typedDuringPrediction += advance.typed }
            currentSuggestion = advance.suggestion
            return
        }

        let debounceDelay = Self.predictionDelayMs(configured: settings.debounceMs,
                                                  force: force)
        let route = settings.provider(for: bundleId)
        let provider = providerOverride ?? ModelProviderFactory.provider(for: route)
        let tone = settings.effectiveTone(for: bundleId)
        let customInstructions = settings.effectiveCustomInstructions(for: bundleId)

        let id = requestID
        activeTask = Task { [weak self] in
            if debounceDelay > 0 {
                // The host app's edit and Accessibility read are part of the
                // requested typing pause, not an additional delay afterwards.
                do { try await Task.sleep(until: inputTime + .milliseconds(debounceDelay), clock: .continuous) }
                catch { return }
            }

            guard let self, !Task.isCancelled, self.requestID == id else { return }
            defer {
                if self.requestID == id { self.activeTask = nil }
            }

            let origin = PredictionOrigin(provider: route)
            let started = DispatchTime.now()
            // A distinctive word already in the draft needs no history,
            // clipboard or window context. Its last character is a letter,
            // so it cannot be a finished sentence to record passively.
            self.lastError = nil
            if !force, let suffix = OfflinePredictor.matchingDraftSuffix(precedingText) {
                origin.usedPredictor()
                offerPrediction(suffix, origin: origin, started: started, request: id)
                return
            }

            let context: PromptContext
            if route == .tailscale {
                // Keep private context out of the provider altogether. It checks the
                // full draft for secrets before extracting the end of the current line.
                context = PromptContext(precedingText: precedingText, bundleIdentifier: bundleId,
                                        maxWords: settings.completionLength.maxWords)
            } else {
                let ragSamples = learning.relevantWritingSamples(
                    for: precedingText,
                    appBundleId: bundleId,
                    domain: domain,
                    strength: settings.personalizationStrength
                )
                let isPlayground = bundleId == "com.freetypist.playground"
                let clipSnippet = isPlayground ? nil : DeepContextCollector.shared.clipboardSnippets(for: bundleId).first
                let deepSummary = isPlayground ? "" : DeepContextCollector.shared.buildSynthesizedContextSummary(
                    currentAppName: appName,
                    currentBundleId: bundleId,
                    activeFieldText: precedingText,
                    windowTitle: windowTitle
                )

                context = PromptContext(
                    precedingText: precedingText,
                    followingText: followingText,
                    appName: appName,
                    bundleIdentifier: bundleId,
                    domain: domain,
                    windowTitle: settings.useWindowEnvironmentContext ? windowTitle : nil,
                    clipboardSnippet: clipSnippet,
                    deepContextSummary: deepSummary,
                    personaDescription: customInstructions,
                    toneInstruction: tone == .custom ? settings.customToneInstructions : tone.promptInstruction,
                    dictionary: settings.personalDictionary,
                    learnedSamples: ragSamples,
                    maxWords: settings.completionLength.maxWords,
                    isAutomatic: !force
                )
            }

            learning.recordPassiveTyping(text: precedingText, appName: appName, bundleId: bundleId,
                                         domain: domain, windowTitle: windowTitle)

            self.isGenerating = true

            do {
                let (completionText, _) = try await PredictionOrigin.$current.withValue(origin) {
                    try await provider.complete(context: context, settings: self.settings) {
                        [weak self] partial, _ in
                        await self?.offerPrediction(partial, origin: origin, started: started, request: id)
                    }
                }

                guard !Task.isCancelled, self.requestID == id else { return }
                self.isGenerating = false
                offerPrediction(completionText, origin: origin, started: started, request: id)
                if bundleId == "com.freetypist.playground", settings.enableWordAlternatives, let currentSuggestion {
                    activeWordAlternatives = SmartWritingFeatures.generateWordAlternatives(
                        primarySuggestion: currentSuggestion.remainingText, precedingText: lastRequestedText, tone: tone)
                } else {
                    activeWordAlternatives = []
                }
            } catch {
                guard !Task.isCancelled, self.requestID == id else { return }
                self.isGenerating = false
                self.lastError = error.localizedDescription
                self.currentSuggestion = nil
                self.activeWordAlternatives = []
            }
        }
    }

    private func matchingPrediction(for text: String) -> (typed: String, suggestion: CompletionItem)? {
        guard let currentSuggestion, currentSuggestion.replacementLength == 0,
              !lastRequestedText.isEmpty, text.hasPrefix(lastRequestedText) else { return nil }
        let typed = String(text.dropFirst(lastRequestedText.count))
        let suggestion = currentSuggestion.remainingText
        guard !typed.isEmpty, suggestion.hasPrefix(typed) else { return nil }
        let remaining = String(suggestion.dropFirst(typed.count))
        // Typing the entire suggestion starts a fresh prediction.
        guard remaining.contains(where: { !$0.isWhitespace }) else { return nil }
        return (typed, CompletionItem(fullText: remaining, providerName: currentSuggestion.providerName))
    }

    /// Returns true when a local edit, a selection or a spelling rule precludes prediction.
    private func offerLocalEdit(in snapshot: TextInputSnapshot, previousTypo: AutocorrectSuggestion?,
                                bundleId: String?, revisitingText: Bool, force: Bool,
                                lastCharacter: Character?) -> Bool {
        let precedingText = lastRequestedText
        let selectedText = lastSelectedText
        let followingText = lastFollowingText
        let appDisablesAutocorrect = settings.rule(for: bundleId)?.disableAutocorrect ?? false
        let canOfferSpelling = settings.showSuggestedTypoFixes && !appDisablesAutocorrect
        if revisitingText || !selectedText.isEmpty || followingText.first?.isLetter == true {
            // Explicitly returning to a word checks it again, even after Escape.
            if canOfferSpelling, offerWordCorrection(in: snapshot, target: .atCaret,
                revisiting: revisitingText) { return true }
            if !selectedText.isEmpty { onTextSelectionChanged(selectedText: selectedText) }
            // Clicking in existing text must not extend or correct a fragment of a valid word.
            if !force || !selectedText.isEmpty || followingText.first?.isLetter == true { return true }
        }

        if settings.enableSlashCommands,
           let match = SmartWritingFeatures.matchSlashCommand(in: precedingText,
               customCommands: settings.slashCommands,
               recentClips: DeepContextCollector.shared.clipboardSnippets(for: bundleId)) {
            activeSlashCommand = match
            currentSuggestion = CompletionItem(fullText: match.expansion, providerName: "Slash (\(match.trigger))",
                                               replacementLength: match.replacementLength)
            stats.recordShown(latencyMs: 0)
            return true
        }

        let emojis = SmartWritingFeatures.matchEmoji(
            in: precedingText,
            enableShortcodes: settings.enableEmojiSuggestions,
            enableEmoticons: settings.suggestEmojiFromEmoticons,
            skinTone: settings.preferredEmojiSkinTone,
            includeNeutralSkinTone: settings.includeNeutralEmojiVariant
        )
        if let topEmoji = emojis.first {
            activeEmojiCandidates = emojis
            currentSuggestion = CompletionItem(fullText: topEmoji.emoji,
                providerName: "Emoji (\(topEmoji.shortcode))", latencyMs: 1, replacementLength: topEmoji.replacementLength)
            stats.recordShown(latencyMs: 1)
            return true
        }

        if let abbreviation = SmartWritingFeatures.matchAbbreviation(in: precedingText, dictionary: settings.personalDictionary) {
            currentSuggestion = CompletionItem(fullText: abbreviation.expansion, providerName: "Abbreviation",
                                               replacementLength: abbreviation.replacementLength)
            stats.recordShown(latencyMs: 0)
            return true
        }

        // Spelling is local and does not wait for the AI completion debounce.
        let sentenceEnded = lastCharacter.map { ".!?".contains($0) } ?? false
        let atWordBoundary = precedingText.last.map { $0.isWhitespace || ".!?,;:".contains($0) } ?? false
        let inlineCorrection = !appDisablesAutocorrect
            && (settings.hideCompletionsOnSuspectedTypo || settings.showSuggestedTypoFixes)
            ? SmartWritingFeatures.detectAutocorrect(in: precedingText, ignoredWords: settings.rememberedSpellings,
                feedback: settings.activeSpellingFeedback) : nil
        let paragraph = atWordBoundary && (sentenceEnded || inlineCorrection != nil)
            && canOfferSpelling ? paragraphCorrection(in: snapshot) : nil
        if let paragraph, paragraph.count > 1 {
            offerParagraphSpelling(paragraph)
            return true
        }

        if let inlineCorrection,
           !isDismissedInlineCorrection(inlineCorrection, precedingText: precedingText, fullText: snapshot.text) {
            if canOfferSpelling { offerAutocorrect(inlineCorrection) }
            else { currentSuggestion = nil }
            return true
        }

        if let paragraph {
            offerParagraphSpelling(paragraph)
            return true
        }
        return canOfferSpelling && !sentenceEnded
            && offerWordCorrection(in: snapshot, target: .recent, previous: previousTypo)
    }

    static func predictionDelayMs(configured: Int, force: Bool) -> Int {
        if force { return 0 }
        // The same pause applies with or without a space. Keep the user's
        // configured typing delay rather than making whitespace a hidden trigger.
        return max(0, configured)
    }

    private func offerPrediction(_ text: String, origin: PredictionOrigin, started: DispatchTime, request: UUID) {
        guard requestID == request, !Task.isCancelled else { return }
        let offered = Self.beforeExistingText(text.trimmingCharacters(in: .newlines), following: lastFollowingText)
        guard offered.hasPrefix(typedDuringPrediction) else {
            // A provider can revise its output. Never append a revision that
            // disagrees with text the writer has already entered.
            currentSuggestion = nil
            return
        }
        let cleaned = String(offered.dropFirst(typedDuringPrediction.count))
        guard !cleaned.trimmingCharacters(in: .whitespaces).isEmpty else {
            currentSuggestion = nil
            return
        }
        let firstOffer = currentSuggestion == nil
        let source = origin.provider.rawValue
        guard currentSuggestion?.remainingText != cleaned || currentSuggestion?.providerName != source else { return }
        if firstOffer {
            lastLatencyMs = Int((DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000)
            stats.recordShown(latencyMs: lastLatencyMs, fromCache: origin.cached)
        }
        currentSuggestion = CompletionItem(fullText: cleaned, providerName: source,
                                          latencyMs: lastLatencyMs, replacementLength: 0)
    }

    // In a mid-line edit, the rest of the line is already in the document.
    // Apply this to streamed words too, before Tab can accept a duplicate.
    static func beforeExistingText(_ suggestion: String, following: String) -> String {
        guard let next = following.first, !next.isNewline else { return suggestion }
        let after = following.prefix(160).prefix(while: { !$0.isNewline })
        let existing = after.split(whereSeparator: \.isWhitespace)
        guard let first = existing.first else { return suggestion }
        var result = suggestion[...]
        let offered = suggestion.split(whereSeparator: \.isWhitespace)
        func sameWord(_ lhs: Substring, _ rhs: Substring) -> Bool {
            if lhs.caseInsensitiveCompare(rhs) == .orderedSame { return true }
            // A trailing sentence mark can already be in the editor. Preserve
            // punctuation inside identifiers and the user's original ending.
            func stem(_ word: Substring) -> Substring {
                guard let last = word.last, ".,;:!?".contains(last) else { return word }
                return word.dropLast()
            }
            let left = stem(lhs)
            return !left.isEmpty && left.caseInsensitiveCompare(stem(rhs)) == .orderedSame
        }
        for index in offered.indices {
            let count = min(existing.count, offered.count - index)
            if (count > 1 || index == offered.count - 1),
               offered[index...].prefix(count).elementsEqual(existing.prefix(count), by: sameWord) {
                result = suggestion[..<offered[index].startIndex]
                break
            }
        }
        if next.isWhitespace || next.isPunctuation {
            while result.last?.isWhitespace == true { result.removeLast() }
        }
        if next.isPunctuation, result.last == first.first { result.removeLast() }
        return String(result)
    }

    struct PreparedAcceptance {
        fileprivate let requestID: UUID
        let text: String
        let deleteCount: Int
        let checksParagraph: Bool
        let replacementRange: NSRange?
        let resultCaret: Int?
        fileprivate let nextWord: Bool
        fileprivate let originalContext: TextEditingContext

        func replacement(in snapshot: TextInputSnapshot) -> TextReplacement? {
            guard snapshot.isValid, snapshot.text == originalContext.text,
                  snapshot.selection == originalContext.selection else { return nil }
            if let replacementRange {
                return TextReplacement(original: snapshot, range: replacementRange, insertion: text, caret: resultCaret)
            }
            return TextReplacement.trailing(text, count: deleteCount, in: snapshot)
        }
    }

    func matchesContext(_ context: TextEditingContext, bundleId: String?) -> Bool {
        canAccept && lastSelectedText == context.selectedText && lastBundleId == bundleId
            && lastRequestedText == context.precedingText && lastFollowingText == context.followingText
    }

    func prepareAcceptance(nextWord: Bool) -> PreparedAcceptance? {
        guard canAccept else { return nil }
        let value: (String, Int)
        var wordOnly = false
        if let paragraph = paragraphSpellingSuggestion { value = (paragraph.trailingInsertion, paragraph.trailingLength) }
        else if let slash = activeSlashCommand { value = (slash.expansion, slash.replacementLength) }
        else if let emoji = activeEmojiCandidates.first { value = (emoji.emoji, emoji.replacementLength) }
        else if let typo = activeAutocorrect { value = (typo.correctedWord, typo.replacementLength) }
        else if let current = currentSuggestion {
            if nextWord && current.replacementLength == 0 {
                guard let word = nextWordParts(current) else { return nil }
                value = (word.accepted, 0)
                wordOnly = true
            } else { value = (current.remainingText, current.replacementLength) }
        } else { return nil }
        guard !value.0.isEmpty else { return nil }
        cancelPrediction()
        return PreparedAcceptance(requestID: requestID, text: value.0, deleteCount: value.1,
                                  checksParagraph: paragraphSpellingSuggestion != nil,
                                  replacementRange: activeAutocorrect?.replacementRange,
                                  resultCaret: activeAutocorrect?.resultCaret, nextWord: wordOnly,
                                  originalContext: TextEditingContext(text: lastRequestedText + lastSelectedText + lastFollowingText,
                                      selection: NSRange(location: lastRequestedText.utf16.count, length: lastSelectedText.utf16.count)))
    }

    private func offerWordCorrection(in snapshot: TextInputSnapshot, target: SentenceSpellingCorrector.WordTarget,
                                     revisiting: Bool = false, previous: AutocorrectSuggestion? = nil) -> Bool {
        guard let edit = SentenceSpellingCorrector.wordCorrection(in: snapshot, target: target,
            ignoredWords: settings.rememberedSpellings, feedback: settings.activeSpellingFeedback,
            ignoredRanges: revisiting ? [] : dismissedSpellingRanges(in: snapshot.text)) else { return false }
        let word = (snapshot.text as NSString).substring(with: edit.range)
        let typo = AutocorrectSuggestion(misspelledWord: word, correctedWord: edit.insertion,
            replacementLength: word.count, replacementRange: edit.range, resultCaret: edit.result.selection.location)
        // The same offer follows the caret as the writer types. Count it
        // once, avoiding a synchronous stats write on every character.
        let alreadyShown = previous?.replacementRange == edit.range && previous?.misspelledWord == word
            && previous?.correctedWord == edit.insertion
        offerAutocorrect(typo, alreadyShown: alreadyShown)
        return true
    }

    private func offerAutocorrect(_ typo: AutocorrectSuggestion, alreadyShown: Bool = false) {
        activeAutocorrect = typo
        currentSuggestion = CompletionItem(fullText: typo.correctedWord, providerName: "Autocorrect",
                                           replacementLength: typo.replacementLength)
        if !alreadyShown { stats.recordShown(latencyMs: 0) }
    }

    private func offerParagraphSpelling(_ correction: SentenceSpellingCorrection) {
        paragraphSpellingSuggestion = correction
        currentSuggestion = CompletionItem(fullText: correction.suggestionText,
            providerName: "Paragraph spelling", replacementLength: correction.trailingLength)
        isGenerating = false
        stats.recordShown(latencyMs: 0)
    }

    /// Statistics and learning are updated only after the target confirms the edit.
    func commitAcceptance(_ acceptance: PreparedAcceptance) {
        guard requestID == acceptance.requestID else { return }
        if acceptance.nextWord { _ = acceptNextWord() }
        else { _ = acceptFull() }
    }

    public func acceptFull() -> (textToInsert: String, deleteBackwardsCount: Int, replacementRange: NSRange?)? {
        guard canAccept else { dismiss(); return nil }
        if let paragraph = paragraphSpellingSuggestion {
            stats.recordAccepted(text: paragraph.wordEdits.map(\.insertion).joined(separator: " "),
                                 appName: lastAppName, source: "Paragraph spelling")
            if !settings.isAppRecordingExcluded(bundleIdentifier: lastBundleId) {
                settings.recordSpellingFeedback(paragraph.spellingPairs, accepted: true)
            }
            dismiss()
            return (paragraph.trailingInsertion, paragraph.trailingLength, nil)
        }
        if let slash = activeSlashCommand {
            stats.recordAccepted(text: slash.expansion, appName: lastAppName, source: "Slash Snippets")
            dismiss()
            return (slash.expansion, slash.replacementLength, nil)
        }

        if let emoji = activeEmojiCandidates.first {
            stats.recordAccepted(text: emoji.emoji, appName: lastAppName, source: "Autocorrect & Emoji")
            dismiss()
            return (emoji.emoji, emoji.replacementLength, nil)
        }

        if let typo = activeAutocorrect {
            stats.recordAccepted(text: typo.correctedWord, appName: lastAppName, source: "Autocorrect & Emoji")
            if !settings.isAppRecordingExcluded(bundleIdentifier: lastBundleId) {
                settings.recordSpellingFeedback([(typo.misspelledWord, typo.correctedWord)], accepted: true)
            }
            dismiss()
            return (typo.correctedWord, typo.replacementLength, typo.replacementRange)
        }

        guard let suggestion = currentSuggestion else { return nil }
        let textToInsert = suggestion.remainingText
        let deleteCount = suggestion.replacementLength
        stats.recordAccepted(text: textToInsert, appName: lastAppName, source: suggestion.providerName)
        if deleteCount == 0 {
            learning.recordAcceptedCompletion(
                precedingText: lastRequestedText,
                acceptedText: textToInsert,
                appName: lastAppName,
                bundleId: lastBundleId,
                domain: lastDomain,
                windowTitle: lastWindowTitle
            )
        }
        if settings.playSoundOnAccept {
            NSSound(named: "Tink")?.play()
        }
        dismiss()
        return (textToInsert, deleteCount, nil)
    }

    public func acceptNextWord() -> String? {
        guard canAccept, let current = currentSuggestion, current.replacementLength == 0 else { return nil }
        cancelPrediction()
        let suggestion = current
        guard let parts = nextWordParts(current) else {
            dismiss()
            return nil
        }
        let word = parts.accepted
        let remaining = parts.remaining
        stats.recordAccepted(text: word, appName: lastAppName, source: suggestion.providerName)
        learning.recordAcceptedCompletion(
            precedingText: lastRequestedText,
            acceptedText: word,
            appName: lastAppName,
            bundleId: lastBundleId,
            domain: lastDomain,
            windowTitle: lastWindowTitle
        )
        lastRequestedText += word

        activeWordAlternatives = []
        if remaining.isEmpty {
            dismiss()
        } else {
            self.currentSuggestion = CompletionItem(fullText: remaining, providerName: suggestion.providerName, latencyMs: suggestion.latencyMs)
        }

        return word
    }

    private func nextWordParts(_ current: CompletionItem) -> (accepted: String, remaining: String)? {
        var suggestion = current
        guard var word = suggestion.advanceOneWord() else { return nil }
        var remaining = suggestion.remainingText
        if !settings.includeTrailingPunctuationOnWordAccept,
           let last = word.last, [".", ",", ";", ":", "!", "?"].contains(last), word.count > 1 {
            word.removeLast()
            // Keep punctuation for a subsequent acceptance instead of losing it.
            remaining = String(last) + remaining
        } else if settings.includeTrailingSpaceOnWordAccept {
            let spacing = String(remaining.prefix(while: \.isWhitespace))
            word += spacing
            remaining = String(remaining.dropFirst(spacing.count))
        }
        return (word, remaining)
    }

    public func acceptAlternative(at index: Int) -> String? {
        guard canAccept, currentSuggestion?.replacementLength == 0 else { return nil }
        if let alt = activeWordAlternatives.first(where: { $0.index == index }) {
            stats.recordAccepted(text: alt.text, appName: lastAppName)
            learning.recordAcceptedCompletion(
                precedingText: lastRequestedText,
                acceptedText: alt.text,
                appName: lastAppName,
                bundleId: lastBundleId,
                domain: lastDomain
            )
            dismiss()
            return alt.text
        }
        return nil
    }

    private var canAccept: Bool {
        settings.isEnabled && !settings.isAppExcluded(bundleIdentifier: lastBundleId)
    }

    func paragraphCorrection(in snapshot: TextInputSnapshot) -> SentenceSpellingCorrection? {
        SentenceSpellingCorrector.correction(in: snapshot, ignoredWords: settings.rememberedSpellings,
            feedback: settings.activeSpellingFeedback,
            ignoredRanges: dismissedSpellingRanges(in: snapshot.text))
    }

    private func isCurrentEnvironment(_ rejection: DismissedSuggestion) -> Bool {
        rejection.bundleId == lastBundleId && rejection.domain == lastDomain && rejection.windowTitle == lastWindowTitle
    }

    private func dismissedSpellingRanges(in text: String) -> [NSRange] {
        dismissedSuggestions.filter { isCurrentEnvironment($0) }
            .flatMap { rejection in
                rejection.spellingRanges.filter { range in
                    // An unchanged prefix anchors the same occurrence as the user
                    // continues typing. Editing that word makes it eligible again.
                    guard NSMaxRange(range) <= rejection.text.utf16.count else { return false }
                    let prefix = (rejection.text as NSString).substring(to: NSMaxRange(range))
                    guard text.hasPrefix(prefix) else { return false }
                    // "im" growing into "immediatly" is a new word to assess,
                    // not the rejected contraction appearing again.
                    return !(prefix.last?.isLetter == true && text.dropFirst(prefix.count).first?.isLetter == true)
                }
            }
    }

    private func isDismissedInlineCorrection(_ correction: AutocorrectSuggestion,
                                             precedingText: String, fullText: String) -> Bool {
        let length = String(precedingText.suffix(correction.replacementLength)).utf16.count
        let range = NSRange(location: precedingText.utf16.count - length, length: length)
        return dismissedSpellingRanges(in: fullText).contains { NSIntersectionRange($0, range).length > 0 }
    }

    /// Called only for an explicit dismissal, never for typing, focus changes or cancellation.
    @discardableResult
    func rejectCurrentSuggestion() -> Bool {
        guard canAccept, currentSuggestion != nil || !activeSynonyms.isEmpty else { return false }
        let text = lastRequestedText + lastSelectedText + lastFollowingText
        let selection = NSRange(location: lastRequestedText.utf16.count, length: lastSelectedText.utf16.count)
        var ranges: [NSRange] = []
        var word: String?
        var correction: String?
        if let typo = activeAutocorrect {
            let removedLength = String(lastRequestedText.suffix(typo.replacementLength)).utf16.count
            ranges = [typo.replacementRange ?? NSRange(location: selection.location - removedLength,
                                                     length: removedLength)]
            word = typo.misspelledWord
            correction = typo.correctedWord
        } else if let paragraph = paragraphSpellingSuggestion {
            ranges = paragraph.wordEdits.map(\.range)
            if ranges.count == 1, let range = ranges.first {
                word = (text as NSString).substring(with: range)
                correction = paragraph.wordEdits.first?.insertion
            }
        }
        let rejection = DismissedSuggestion(text: text, selection: selection, bundleId: lastBundleId,
            domain: lastDomain, windowTitle: lastWindowTitle, spellingRanges: ranges, singleWord: word != nil)
        // Only a single, explicit choice is evidence about a spelling. A batch
        // dismissal can mean "not now" and must not train on all its words.
        if let word, let correction, !settings.isAppRecordingExcluded(bundleIdentifier: lastBundleId) {
            settings.recordSpellingFeedback([(word, correction)], accepted: false)
        }
        dismiss()
        dismissedSuggestions.append(rejection)
        if dismissedSuggestions.count > 16 { dismissedSuggestions.removeFirst() }
        return true
    }

    @discardableResult
    func handleEscape() -> Bool {
        guard settings.escapeBehavior != .passToApp, rejectCurrentSuggestion() else { return false }
        switch settings.escapeBehavior {
        case .pauseBriefly: settings.pausedUntilDate = Date().addingTimeInterval(15)
        case .offUntilAppSwitch: settings.pausedAppBundleId = lastBundleId
        case .dismissThenPassToApp, .passToApp: break
        }
        return true
    }

    /// A new key invalidates pending work immediately. A visible stream can
    /// still be advanced once the host app confirms what was actually typed.
    func cancelPendingPrediction() {
        if activeTask != nil, currentSuggestion == nil { cancelPrediction() }
    }

    private func cancelPrediction() {
        requestID = UUID()
        typedDuringPrediction = ""
        activeTask?.cancel()
        activeTask = nil
        if isGenerating { isGenerating = false }
    }

    public func dismiss() {
        cancelPrediction()
        if lastError != nil { lastError = nil }
        if currentSuggestion != nil { currentSuggestion = nil }
        if activeAutocorrect != nil { activeAutocorrect = nil }
        if paragraphSpellingSuggestion != nil { paragraphSpellingSuggestion = nil }
        if !activeEmojiCandidates.isEmpty { activeEmojiCandidates = [] }
        if !activeWordAlternatives.isEmpty { activeWordAlternatives = [] }
        if !activeSynonyms.isEmpty { activeSynonyms = [] }
        if activeSlashCommand != nil { activeSlashCommand = nil }
    }
}
