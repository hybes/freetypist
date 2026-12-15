import AppKit
import XCTest
@testable import FreeTypist

final class PredictionPipelineTests: XCTestCase {
    private let bundle = "com.freetypist.playground"

    override class func setUp() {
        super.setUp()
        let id = UUID().uuidString
        setenv("FREETYPIST_DATA_DIRECTORY", "/tmp/freetypist-pipeline-tests-\(id)", 1)
        setenv("FREETYPIST_DEFAULTS_SUITE", "com.freetypist.pipeline.\(id)", 1)
    }

    private func settings() -> AppSettings {
        let suite = "com.freetypist.stream.\(UUID().uuidString)"
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite)!)
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        settings.activeProvider = .mock
        settings.debounceMs = 0
        settings.enableWordAlternatives = false
        return settings
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && .now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    @MainActor
    func testTypingThroughStreamKeepsGeneratingWithoutRepeatingTypedText() async throws {
        let provider = PausedStream()
        let engine = CompletionEngine(settings: settings(), provider: provider)
        engine.onTextContextChanged(precedingText: "We should ", bundleId: bundle)
        try await waitFor { engine.currentSuggestion?.remainingText == "start" }
        for (typed, remaining) in [("s", "tart"), ("sta", "rt")] {
            engine.onTextContextChanged(precedingText: "We should " + typed, bundleId: bundle)
            XCTAssertEqual(engine.currentSuggestion?.remainingText, remaining)
            XCTAssertTrue(engine.isGenerating)
        }
        await provider.finish()
        try await waitFor { !engine.isGenerating }
        let requests = await provider.requests
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(engine.currentSuggestion?.remainingText, "rt today")
        let acceptance = try XCTUnwrap(engine.prepareAcceptance(nextWord: false))
        let text = "We should sta"
        let input = TextInputSnapshot(identity: 1, text: text, selection: NSRange(location: text.utf16.count, length: 0))
        XCTAssertEqual(acceptance.replacement(in: input)?.result.text, "We should start today")
        engine.dismiss()
    }

    @MainActor
    func testRevisedStreamCannotChangeWhatWasTyped() async throws {
        let provider = PausedStream()
        let engine = CompletionEngine(settings: settings(), provider: provider)
        engine.onTextContextChanged(precedingText: "We should ", bundleId: bundle)
        try await waitFor { engine.currentSuggestion != nil }
        engine.onTextContextChanged(precedingText: "We should sta", bundleId: bundle)
        await provider.finish(with: "review this")
        try await waitFor { !engine.isGenerating }
        XCTAssertNil(engine.currentSuggestion)
        XCTAssertNil(engine.prepareAcceptance(nextWord: false))
    }

    @MainActor
    func testTypingAnAbbreviationOverridesMatchingStream() async throws {
        let provider = PausedStream()
        let settings = settings()
        settings.personalDictionary = ["sta": "set the agenda"]
        let engine = CompletionEngine(settings: settings, provider: provider)
        engine.onTextContextChanged(precedingText: "We should ", bundleId: bundle)
        try await waitFor { engine.currentSuggestion != nil }
        engine.onTextContextChanged(precedingText: "We should sta", bundleId: bundle)
        XCTAssertFalse(engine.isGenerating)
        await provider.finish()
        XCTAssertEqual(engine.currentSuggestion?.remainingText, "set the agenda")
        XCTAssertEqual(engine.currentSuggestion?.replacementLength, 3)
        engine.dismiss()
    }

    @MainActor
    func testChangingProviderOrDomainNeverReusesStream() async throws {
        let provider = PausedStream()
        let settings = settings()
        let engine = CompletionEngine(settings: settings, provider: provider)
        engine.onTextContextChanged(precedingText: "We should ", bundleId: bundle, domain: "one.example")
        try await waitFor { engine.currentSuggestion != nil }
        engine.onTextContextChanged(precedingText: "We should st", bundleId: bundle, domain: "two.example")
        XCTAssertNil(engine.currentSuggestion)
        settings.activeProvider = .localEmbedded
        await provider.finish()
        XCTAssertNil(engine.currentSuggestion)
        XCTAssertFalse(engine.isGenerating)
    }

    @MainActor
    func testAccessibilityReadCountsTowardsThePredictionDelayAndPendingWorkCanBeCancelled() async throws {
        let provider = PausedStream()
        let settings = settings()
        settings.debounceMs = 10_000
        let engine = CompletionEngine(settings: settings, provider: provider)
        engine.onTextContextChanged(precedingText: "An old draft ", bundleId: bundle)
        engine.cancelPendingPrediction()
        engine.onTextContextChanged(precedingText: "We should ", bundleId: bundle, inputTime: .now - .seconds(11))
        try await waitFor { engine.currentSuggestion != nil }
        let requests = await provider.requests
        XCTAssertEqual(requests, 1)
        await provider.finish()
        engine.dismiss()
    }

    @MainActor
    func testPrivateWindowsAndAppRecordingRulesAlsoApplyToForcedSuggestions() {
        let settings = settings()
        settings.learnSpellingPreferences = true
        settings.appRules = [AppRule(bundleIdentifier: "test.writer", appName: "Writer", isExcluded: false,
                                     stopRecordingWriting: true)]
        let engine = CompletionEngine(settings: settings)
        engine.onTextContextChanged(precedingText: "Check speelling ", bundleId: "test.writer",
                                    windowTitle: "Private Browsing", force: true)
        XCTAssertNil(engine.currentSuggestion)
        engine.onTextContextChanged(precedingText: "Check speelling ", bundleId: "test.writer", force: true)
        XCTAssertTrue(engine.handleEscape())
        engine.onTextContextChanged(precedingText: "Check speelling ", bundleId: "test.writer", force: true)
        XCTAssertNotNil(engine.acceptFull())
        XCTAssertTrue(settings.spellingFeedback.isEmpty)
    }

    @MainActor
    func testBuiltInFallbackIdentifiesItselfAndIsNotACacheHit() async throws {
        let settings = settings()
        settings.activeProvider = .localEmbedded
        settings.recordUsageStatistics = true
        let suite = "com.freetypist.source.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let stats = StatsManager(userDefaults: defaults, statsFileURL: AppStorage.directory
            .appendingPathComponent(UUID().uuidString), settings: settings)
        let engine = CompletionEngine(settings: settings, stats: stats, provider: MockProvider())
        engine.onTextContextChanged(precedingText: "Thank you for ", bundleId: bundle)
        try await waitFor { engine.currentSuggestion != nil }
        XCTAssertEqual(engine.currentSuggestion?.providerName, AIProviderType.mock.rawValue)
        XCTAssertEqual(stats.dailyHistory.last?.cacheHits, 0)
        engine.dismiss()
    }

    @MainActor
    func testMovingTheCursorDoesNotSendAnExistingDraft() async throws {
        let settings = settings()
        settings.activeProvider = .tailscale
        let provider = PausedStream()
        let engine = CompletionEngine(settings: settings, provider: provider)
        await provider.finish()
        engine.onTextContextChanged(precedingText: "An existing draft ", bundleId: bundle, caretMoved: true)
        try await Task.sleep(for: .milliseconds(35))
        let count = await provider.requests
        XCTAssertEqual(count, 0)
        engine.onTextContextChanged(precedingText: "An existing draft ", bundleId: bundle, force: true)
        try await waitFor { engine.currentSuggestion != nil }
        let finalCount = await provider.requests
        XCTAssertEqual(finalCount, 1)
    }

    @MainActor
    func testPlaygroundShortcutRequestsASuggestion() throws {
        let view = GhostAwareNSTextView(frame: .zero)
        view.spellingSettings = settings()
        var calls = 0
        view.onRequest = { calls += 1 }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .shift],
            timestamp: 0, windowNumber: 0, context: nil, characters: " ", charactersIgnoringModifiers: " ",
            isARepeat: false, keyCode: 49))
        view.keyDown(with: event)
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(view.string.isEmpty)
    }

    func testRequestShortcutRequiresControlShiftSpace() {
        XCTAssertTrue(WritingShortcut.requestsCompletion(keyCode: 49, modifiers: [.control, .shift]))
        for modifiers: NSEvent.ModifierFlags in [[], [.control], [.shift], [.control, .option],
                                                 [.control, .shift, .command], [.control, .shift, .option]] {
            XCTAssertFalse(WritingShortcut.requestsCompletion(keyCode: 49, modifiers: modifiers))
        }
        for key: UInt16 in [36, 76, 48, 1] {
            XCTAssertFalse(WritingShortcut.requestsCompletion(keyCode: key, modifiers: [.control, .shift]))
        }
    }

    func testUnfinishedTokensDoNotTriggerCleanupAndSentenceEndsRequireSpace() throws {
        var stream = CompletionStream()
        XCTAssertFalse(try stream.consume(": ping"))
        XCTAssertFalse(try stream.consume(#"data: {"choices":[{"delta":{"content":"docum"}}]}"#))
        XCTAssertTrue(try stream.consume(#"data: {"choices":[{"delta":{"content":"ent for"}}]}"#))
        XCTAssertEqual(stream.completion(context: PromptContext(precedingText: "Review the ")), "document ")
        XCTAssertTrue(try stream.consume("data: [DONE]"))
        XCTAssertEqual(stream.completion(context: PromptContext(precedingText: "Review the ")), "document for")
        for text in ["Done.", "Ready?", "Thanks!"] {
            let grammar = try XCTUnwrap(PromptBuilder.completionPrompt(context: PromptContext(precedingText: text)).grammar)
            XCTAssertTrue(grammar.hasPrefix(#"root ::= " " ["#))
        }
    }

    @MainActor
    func testLongDocumentsKeepWordBoundariesAndExactReplacementRanges() {
        let prefix = String(repeating: "An earlier line 👩🏽‍💻\n", count: 1_000)
        let repeated = SmartWritingFeatures.detectAutocorrect(in: prefix + "The  the ")
        XCTAssertEqual(repeated?.correctedWord, "The ")
        XCTAssertEqual(repeated?.replacementLength, "The  the ".count)
        XCTAssertNil(SmartWritingFeatures.detectAutocorrect(in: prefix + "The\nthe "))
        XCTAssertEqual(SmartWritingFeatures.detectAutocorrect(in: prefix + "speelling. ")?.correctedWord, "spelling. ")
        let abbreviation = SmartWritingFeatures.matchAbbreviation(in: prefix + "FYI  ", dictionary: ["fyi": "for your information"])
        XCTAssertEqual(abbreviation?.expansion, "for your information  ")
        XCTAssertEqual(abbreviation?.replacementLength, 5)
        XCTAssertEqual(PromptBuilder.cleanCompletionText("check   [this]  tomorrow", precedingText: prefix + "Please CHECK [this]"),
                       "  tomorrow")
    }

    @MainActor
    func testUnfinishedWordChecksPreserveRealRepairsAndRecheckAtBoundaries() {
        for prefix in ["appl", "appli", "applic", "applica", "applicat", "applicati", "applicatio"] {
            XCTAssertNil(SmartWritingFeatures.detectAutocorrect(in: "Open the " + prefix))
        }
        XCTAssertEqual(SmartWritingFeatures.detectAutocorrect(in: "Please aactual")?.correctedWord, "actual")
        XCTAssertEqual(SmartWritingFeatures.detectAutocorrect(in: "Please shoudl")?.correctedWord, "should")
        XCTAssertNil(SmartWritingFeatures.detectAutocorrect(in: "This brings hapines"))
        XCTAssertEqual(SmartWritingFeatures.detectAutocorrect(in: "This brings hapiness")?.correctedWord, "happiness")
        XCTAssertEqual(SmartWritingFeatures.detectAutocorrect(in: "This brings hapiness ")?.correctedWord, "happiness ")
    }

    @MainActor
    func testRepeatedParagraphChecksRespectProtectedTextAndUpdatedExclusions() throws {
        let prefix = String(repeating: "x", count: 1200)
            + " 👩🏽‍💻 `speelling`speelling/path speelling@example.org (www.speelling.org) speelling42 "
        let text = prefix + "speelling"
        let snapshot = TextInputSnapshot(identity: 1, text: text, selection: NSRange(location: text.utf16.count, length: 0))
        let fix = try XCTUnwrap(SentenceSpellingCorrector.correction(in: snapshot))
        XCTAssertEqual(fix.count, 1)
        XCTAssertEqual(fix.edit.result.text, prefix + "spelling")
        XCTAssertNil(SentenceSpellingCorrector.correction(in: snapshot, ignoredRanges: [fix.edit.range]))
        XCTAssertNil(SentenceSpellingCorrector.wordCorrection(in: snapshot, ignoredWords: ["speelling"]))
        XCTAssertEqual(SentenceSpellingCorrector.wordCorrection(in: snapshot)?.result.text, prefix + "spelling")
        let edited = prefix + "speelling/path"
        let protected = TextInputSnapshot(identity: 1, text: edited, selection: NSRange(location: edited.utf16.count, length: 0))
        XCTAssertNil(SentenceSpellingCorrector.correction(in: protected))
    }

    func testLengthLimitAvoidsLeavingDanglingPhrases() {
        XCTAssertEqual(PromptBuilder.finishAtWordLimit(" update its colours and ", maxWords: 4), " update its colours")
        XCTAssertEqual(PromptBuilder.finishAtWordLimit("the icons for the ", maxWords: 4), "the icons")
        XCTAssertEqual(PromptBuilder.finishAtWordLimit("the settings on your ", maxWords: 4), "the settings")
        XCTAssertEqual(PromptBuilder.finishAtWordLimit(" what I asked for ", maxWords: 4), " what I asked for")
        XCTAssertEqual(PromptBuilder.finishAtWordLimit("to the office.", maxWords: 3), "to the office.")
        XCTAssertNil(PromptBuilder.finishAtWordLimit("update its colours and ", maxWords: 7))
    }

    @MainActor
    func testDistinctiveTermsComeFromThisDraftWithoutWaitingForAModel() async throws {
        let provider = PausedStream()
        let engine = CompletionEngine(settings: settings(), provider: provider)
        defer { engine.dismiss() }
        engine.onTextContextChanged(precedingText: "I installed FreeTypist. Can we hide FreeT", bundleId: bundle)
        try await waitFor { engine.currentSuggestion?.remainingText == "ypist" }
        let requests = await provider.requests
        XCTAssertEqual(requests, 0)
        XCTAssertEqual(engine.prepareAcceptance(nextWord: false)?.text, "ypist")
        XCTAssertEqual(OfflinePredictor.matchingDraftSuffix("Check the configuration. Load the configu"), "ration")
        XCTAssertNil(OfflinePredictor.matchingDraftSuffix("FreeType and FreeTypist both start with FreeT"))
        XCTAssertNil(OfflinePredictor.matchingDraftSuffix("FreeT and FreeTypist both start with FreeT"))
        XCTAssertNil(OfflinePredictor.matchingDraftSuffix("Please proofread this. Please "))
        XCTAssertNil(OfflinePredictor.matchingDraftSuffix("token=SecretExample\nSecret"))
        XCTAssertNil(OfflinePredictor.matchingDraftSuffix("https://FreeTypist.example FreeT"))
    }

    func testCaretAndSelectionCannotSplitACharacter() {
        for text in ["👨‍👩‍👧‍👦", "e\u{301}", "🇬🇧", "\r\n"] {
            for offset in 1..<text.utf16.count {
                XCTAssertFalse(TextEditingContext.isValidRange(NSRange(location: offset, length: 0), in: text))
                XCTAssertFalse(TextEditingContext.isValidRange(NSRange(location: 0, length: offset), in: text))
            }
            XCTAssertTrue(TextEditingContext.isValidRange(NSRange(location: 0, length: text.utf16.count), in: text))
        }
    }
}

/// Hold the last chunk until the test has made its edit, even after cancellation.
private actor PausedStream: ModelProvider {
    private var resume: CheckedContinuation<String, Never>?
    private var result: String?
    private(set) var requests = 0

    func finish(with value: String = "start today") {
        result = value
        resume?.resume(returning: value)
        resume = nil
    }

    func complete(context: PromptContext, settings: AppSettings) async throws -> (text: String, latencyMs: Int) {
        ("start today", 50)
    }

    func complete(context: PromptContext, settings: AppSettings,
                  onProgress: @escaping @Sendable (String, Int) async -> Void) async throws -> (text: String, latencyMs: Int) {
        requests += 1
        await onProgress("start", 10)
        let final = await withCheckedContinuation { continuation in
            if let result { continuation.resume(returning: result) }
            else { resume = continuation }
        }
        await onProgress(final, 50)
        return (final, 50)
    }

    func testConnection(settings: AppSettings) async throws -> (success: Bool, message: String, latencyMs: Int) {
        (true, "", 0)
    }
}
