import XCTest
@testable import FreeTypist

final class CompletionQualityTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        let id = UUID().uuidString
        setenv("FREETYPIST_DATA_DIRECTORY", "/tmp/freetypist-quality-tests-\(id)", 1)
        setenv("FREETYPIST_DEFAULTS_SUITE", "com.freetypist.quality.\(id)", 1)
    }

    func testRejectsOldSentenceEchoesAndPreservesWordBoundaries() {
        let prefix = "Thank you for giving me the screenshot. We should make a way"
        XCTAssertEqual(PromptBuilder.cleanCompletionText("Thank you for giving me", precedingText: prefix), "")
        XCTAssertEqual(PromptBuilder.cleanCompletionText("make a way make a way", precedingText: prefix), "")
        XCTAssertEqual(PromptBuilder.cleanCompletionText("Thank you", precedingText: "Done."), " Thank you")
        XCTAssertEqual(PromptBuilder.cleanCompletionText("can help", precedingText: "I"), " can help")
        XCTAssertEqual(PromptBuilder.cleanCompletionText("I hope", precedingText: "as"), " I hope")
        XCTAssertEqual(PromptBuilder.cleanCompletionText("tion", precedingText: "We need configura"), "tion")
        XCTAssertEqual(PromptBuilder.cleanCompletionText("your help. Your help means a lot.", precedingText: "Thanks for "), "your help.")
        XCTAssertEqual(PromptBuilder.cleanCompletionText("your help with this proj", precedingText: "Thanks for ",
                                                       maxWords: 7, truncated: true).trimmingCharacters(in: .whitespaces),
                       "your help with this")
    }

    func testPromptDoesNotTreatShortcutsOrUnrelatedWindowsAsThingsToWrite() {
        let context = PromptContext(precedingText: "Thank you for ", appName: "TextEdit",
                                    deepContextSummary: "T3 Code (Nightly): disable Cotypist and enable FreeTypist",
                                    dictionary: ["btw": "by the way", "eod": "by the end of the day"])
        XCTAssertFalse(PromptBuilder.buildSystemPrompt(context: context).contains("btw"))
        XCTAssertFalse(PromptBuilder.buildUserPrompt(context: context).contains("Cotypist"))
    }

    func testContinuationDoesNotAnswerTheWriter() {
        for draft in ["the suggestions feel off tbh - ", "it seems slow – ", "any ideas?", "i don't think so. "] {
            for reply in [" yes", "Yes, please review them!", "Sure, try this.", "Of course!", "I can help you."] {
                XCTAssertEqual(PromptBuilder.cleanCompletionText(reply, precedingText: draft), "")
            }
        }
        XCTAssertEqual(PromptBuilder.cleanCompletionText("yes please", precedingText: "I said "), "yes please")
        XCTAssertEqual(PromptBuilder.cleanCompletionText("they feel too formal", precedingText: "it's off - "),
                       "they feel too formal")
    }

    func testAutomaticConfidenceIsCheckedBeforePublishingTheFirstWord() throws {
        func stream(_ draft: String, _ pieces: [(String, Double)], automatic: Bool = true) throws -> CompletionStream {
            let context = PromptContext(precedingText: draft, isAutomatic: automatic)
            let prompt = PromptBuilder.completionPrompt(context: context)
            var stream = CompletionStream(context: context, prompt: prompt)
            for (token, probability) in pieces {
                let choice: [String: Any] = [
                    "delta": ["content": token],
                    "logprobs": ["content": [["token": token, "logprob": log(probability)]]]
                ]
                let data = try JSONSerialization.data(withJSONObject: ["choices": [choice]])
                try stream.consume("data: " + String(decoding: data, as: UTF8.self))
                if stream.declined {
                    XCTAssertTrue(stream.finished)
                    XCTAssertEqual(stream.completion(context: context, prompt: prompt), "")
                    break
                }
            }
            return stream
        }
        XCTAssertTrue(try stream("it's slow - ", [(" ", 1), ("it", 0.12)]).declined)
        XCTAssertTrue(try stream("I think we should ", [(" go", 0.04)]).declined)
        XCTAssertFalse(try stream("I think we should ", [(" go", 0.04)], automatic: false).declined)
        XCTAssertFalse(try stream("it's slow - ", [(" it", 0.53), (" really", 0.02)]).declined)
        XCTAssertFalse(try stream("we need to improve the perform", [(" perform", 0.001), ("ance", 0.01)]).declined)
        XCTAssertTrue(try stream("I think we should", [(" should", 1), (" go", 0.04)]).declined)
        XCTAssertFalse(try stream("we need the docum", [(" document", 0.01)]).declined)
    }

    func testStyleDefaultsFollowTheDraftAndPreserveCustomInstructions() throws {
        let name = "com.freetypist.quality.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("Write in a friendly, professional and empathetic voice. Keep your sentences short, concise and readable.",
                     forKey: "ft_personaDescription")
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.personaDescription, AppSettings.defaultStyle)
        settings.selectedTone = .natural
        settings.customToneInstructions = "Use a formal greeting."
        XCTAssertEqual(settings.effectiveCustomInstructions(for: nil), "")
        settings.personaDescription = "Use British spellings."
        XCTAssertEqual(AppSettings(defaults: defaults).effectiveCustomInstructions(for: nil), "Use British spellings.")
    }

    @MainActor
    func testDoesNotInsertTheRestOfAnExistingLineTwice() {
        XCTAssertEqual(CompletionEngine.beforeExistingText(" the report tomorrow morning", following: " tomorrow morning"), " the report")
        XCTAssertEqual(CompletionEngine.beforeExistingText(" today tomorrow ", following: " tomorrow morning"), " today")
        XCTAssertEqual(CompletionEngine.beforeExistingText(" tomorrow", following: " tomorrow"), "")
        XCTAssertEqual(CompletionEngine.beforeExistingText(" today.", following: "."), " today")
        XCTAssertEqual(CompletionEngine.beforeExistingText(" a report", following: "\na report"), " a report")
    }

    func testPromptKeepsOnlyRelevantLinesFromTheCurrentTopic() {
        let context = PromptContext(precedingText: "The mobile menu is fine.\nPlease send the train timetable ",
            deepContextSummary: "Review mobile menu options\nTrain timetable for Monday\nA garden party")
        let prompt = PromptBuilder.buildUserPrompt(context: context)
        XCTAssertTrue(prompt.contains("Train timetable for Monday"))
        XCTAssertFalse(prompt.contains("Review mobile menu options"))
        XCTAssertFalse(prompt.contains("garden party"))
        let messages = PromptBuilder.completionMessages(context: PromptContext(precedingText: "We need to "))
        XCTAssertFalse(messages.contains { $0["content"]?.contains("mobile menu") == true })
        XCTAssertFalse(PromptBuilder.isRelevantBackground("I think we need a new computer", to: "I think we need to "))
    }

    func testContinuationsDoNotAnswerTheWriterOrInventTheirName() {
        XCTAssertEqual(PromptBuilder.cleanCompletionText(" Yes, of course.", precedingText: "Is that right?"), "")
        XCTAssertEqual(PromptBuilder.cleanCompletionText("If so, when?", precedingText: "Can you help? "), "If so, when?")
        XCTAssertEqual(PromptBuilder.cleanCompletionText(" Alex.", precedingText: "Hello, my name is "), "")
        XCTAssertEqual(PromptBuilder.cleanCompletionText("ex.", precedingText: "My name is Al",
                                                         preservesWordBoundary: true), "ex.")
        let prompt = PromptBuilder.completionPrompt(context: PromptContext(precedingText: "The build passed."))
        XCTAssertTrue(prompt.grammar?.hasPrefix(#"root ::= " " "#) == true)
    }

    func testOfflineSuggestionsAvoidUnrelatedClaimsAndAmbiguousStems() {
        let predictor = OfflinePredictor()
        func suggest(_ text: String) -> String {
            predictor.complete(context: PromptContext(precedingText: text, bundleIdentifier: "com.freetypist.playground"), tone: .natural)
        }
        for prefix in ["We need to ", "The issue is ", "I think ", "Can we ", "Let's focus on ",
                       "My dog likes the", "I have some", "We can work", "Please send the pro", "This is comp",
                       "NoThank you for ", "Book a train to "] {
            XCTAssertEqual(suggest(prefix), "", prefix)
        }
        XCTAssertEqual(suggest("Thank you for "), "your help")
        XCTAssertEqual(suggest("That sounds good to"), " me")
        XCTAssertEqual(suggest("I'll check the configura"), "tion")
    }

    func testLearningDoesNotTurnAnAcceptedSuffixIntoANewWordOrBreakTiesArbitrarily() {
        let learning = LearningEngine(storageURL: AppStorage.directory.appendingPathComponent(UUID().uuidString))
        let records = [
            WritingHistoryRecord(appBundleIdentifier: "test.editor", appName: "Test",
                textUpToCursor: "Please send the docum", acceptedCompletion: "ent", wasAcceptedCompletion: true),
            WritingHistoryRecord(appBundleIdentifier: "test.editor", appName: "Test",
                textUpToCursor: "Next stop is ", acceptedCompletion: "York", wasAcceptedCompletion: true),
            WritingHistoryRecord(appBundleIdentifier: "test.editor", appName: "Test",
                textUpToCursor: "Next stop is ", acceptedCompletion: "Bath", wasAcceptedCompletion: true)
        ]
        _ = learning.importMigratedRecords(records)
        XCTAssertNotEqual(learning.predictFromLearnedHistory(precedingText: "Please send the docum", strength: .strong), " ent")
        XCTAssertNil(learning.predictFromLearnedHistory(precedingText: "Next stop is ", strength: .strong))
    }

    func testWeakWordNeverAppearsInStreamOrFinalResult() throws {
        let context = PromptContext(precedingText: "Thank you for ", isAutomatic: true)
        let prompt = PromptBuilder.completionPrompt(context: context)
        var stream = CompletionStream(context: context, prompt: prompt)
        try stream.consume(#"data: {"choices":[{"delta":{"content":" your"},"logprobs":{"content":[{"token":" your","logprob":-0.2}]}}]}"#)
        try stream.consume(#"data: {"choices":[{"delta":{"content":" hamster"},"logprobs":{"content":[{"token":" hamster","logprob":-4.3}]}}]}"#)
        XCTAssertEqual(stream.completion(context: context), "your")
        try stream.consume(#"data: {"choices":[{"delta":{"content":" photos "},"finish_reason":"length"}]}"#)
        XCTAssertEqual(stream.completion(context: context), "your")

        var uncertain = CompletionStream(context: context, prompt: prompt)
        try uncertain.consume(#"data: {"choices":[{"delta":{"content":" hamster"},"logprobs":{"content":[{"token":" hamster","logprob":-3.1}]}}]}"#)
        try uncertain.consume(#"data: {"choices":[{"delta":{"content":" photos \n"}}]}"#)
        XCTAssertEqual(uncertain.completion(context: context), "")
        try uncertain.consume("data: [DONE]")
        XCTAssertEqual(uncertain.completion(context: context), "")
    }

    func testConfidenceDoesNotPenaliseForcedPrefixesOrSubwordTokens() throws {
        let context = PromptContext(precedingText: "Please send the docum", isAutomatic: true)
        var stream = CompletionStream(context: context, prompt: PromptBuilder.completionPrompt(context: context))
        try stream.consume(#"data: {"choices":[{"delta":{"content":" docum"},"logprobs":{"content":[{"token":" docum","logprob":-6}]}}]}"#)
        try stream.consume(#"data: {"choices":[{"delta":{"content":"ent"},"logprobs":{"content":[{"token":"ent","logprob":-4}]}}]}"#)
        try stream.consume(#"data: {"choices":[{"delta":{"content":" tomorrow"},"logprobs":{"content":[{"token":" tomorrow","logprob":-4}]},"finish_reason":"stop"}]}"#)
        XCTAssertEqual(stream.completion(context: context), "ent")
    }

    func testScoredWordsInOneEventStopAtTheFirstWeakWordOnlyOnAutomaticRequests() throws {
        let event = #"data: {"choices":[{"delta":{"content":" your help tomorrow"},"logprobs":{"content":[{"token":" your","logprob":-0.1},{"token":" help","logprob":-0.3},{"token":" tomorrow","logprob":-3}]},"finish_reason":"stop"}]}"#
        for automatic in [true, false] {
            let context = PromptContext(precedingText: "Thank you for ", isAutomatic: automatic)
            var stream = CompletionStream(context: context, prompt: PromptBuilder.completionPrompt(context: context))
            XCTAssertTrue(try stream.consume(event))
            XCTAssertTrue(stream.finished)
            XCTAssertFalse(try stream.consume(#"data: {"choices":[{"delta":{"content":" again"}}]}"#))
            XCTAssertEqual(stream.completion(context: context), automatic ? "your help" : "your help tomorrow")
        }
    }

    @MainActor
    func testInlineCorrectionsForReportedRepeatedKeystrokesAndPunctuation() {
        for (wrong, right) in [("outsiide", "outside"), ("playgroundnd", "playground"),
                               ("correcetions", "corrections"), ("reeplacement", "replacement"),
                               ("aactual", "actual"), ("speelling", "spelling"), ("sentencee", "sentence")] {
            for suffix in ["", " ", ", ", "."] {
                let result = SmartWritingFeatures.detectAutocorrect(in: "Please check \(wrong)\(suffix)")
                XCTAssertEqual(result?.correctedWord, right + suffix, wrong + suffix)
                XCTAssertEqual(result?.replacementLength, wrong.count + suffix.count, wrong + suffix)
            }
        }
        XCTAssertNil(SmartWritingFeatures.detectAutocorrect(in: "https://example.com/outsiide"))
        XCTAssertNil(SmartWritingFeatures.detectAutocorrect(in: "configuration"))
    }

    @MainActor
    func testCorrectionDoesNotWaitForModelDebounce() {
        let defaults = UserDefaults(suiteName: "com.freetypist.quality.debounce.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        settings.debounceMs = 1_000
        settings.showSuggestedTypoFixes = true
        settings.isEnabled = true
        let engine = CompletionEngine(settings: settings)
        engine.onTextContextChanged(precedingText: "Please check the correcetions, ",
                                    appName: "TextEdit", bundleId: "com.apple.TextEdit")
        XCTAssertEqual(engine.activeAutocorrect?.correctedWord, "corrections, ")
        XCTAssertFalse(engine.isGenerating)
        engine.dismiss()
    }

    @MainActor
    func testParagraphSpellingIsImmediateEvenWithLongModelDelay() throws {
        let defaults = UserDefaults(suiteName: "com.freetypist.quality.fast-spelling.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        settings.debounceMs = 1_000
        let engine = CompletionEngine(settings: settings)
        for text in [
            "Please check the speelling and reeplacement in this sentence.",
            "Please check the speelling and reeplacement ",
            "Please check the speelling and reeplacement."
        ] {
            let start = ContinuousClock.now
            engine.onTextContextChanged(precedingText: text, bundleId: "com.apple.TextEdit")
            // No task yield or timer: corrections must be ready in the same call.
            XCTAssertEqual(engine.paragraphSpellingSuggestion?.count, 2)
            XCTAssertFalse(engine.isGenerating)
            print("LOCAL SPELLING offer: \(start.duration(to: .now))")
            engine.dismiss()
        }
    }

    @MainActor
    func testRevisitingAWordCorrectsItsEntireRangeWithMidLinePredictionsDisabled() throws {
        let defaults = UserDefaults(suiteName: "com.freetypist.quality.caret-spelling.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        settings.enableMidLineCompletions = false
        settings.debounceMs = 1_000
        let engine = CompletionEngine(settings: settings)
        let text = "👩🏽‍💻 Check speelling and reeplacement, please."
        let wordRange = (text as NSString).range(of: "speelling")
        for offset in 0...wordRange.length {
            let snapshot = TextInputSnapshot(identity: 42, text: text,
                selection: NSRange(location: wordRange.location + offset, length: 0))
            let context = snapshot.context
            engine.onTextContextChanged(precedingText: context.precedingText, followingText: context.followingText,
                bundleId: "test.editor", caretMoved: true)
            XCTAssertEqual(engine.activeAutocorrect?.misspelledWord, "speelling")
            XCTAssertEqual(engine.activeAutocorrect?.correctedWord, "spelling")
            XCTAssertNil(engine.paragraphSpellingSuggestion)
            XCTAssertTrue(engine.matchesContext(context, bundleId: "test.editor"))
            let acceptance = try XCTUnwrap(engine.prepareAcceptance(nextWord: offset % 2 == 0))
            let edit = try XCTUnwrap(acceptance.replacement(in: snapshot))
            XCTAssertEqual(edit.result.text, "👩🏽‍💻 Check spelling and reeplacement, please.")
            XCTAssertEqual(edit.result.selection.location, wordRange.location + "spelling".utf16.count)
            engine.commitAcceptance(acceptance)
        }
    }

    @MainActor
    func testSelectingAMisspeltWordOffersCorrectionAndRejectsMovedCaret() throws {
        let engine = CompletionEngine()
        let text = "Check speelling and reeplacement."
        let selection = (text as NSString).range(of: "speelling")
        let snapshot = TextInputSnapshot(identity: 42, text: text, selection: selection)
        let context = snapshot.context
        engine.onTextContextChanged(precedingText: context.precedingText, followingText: context.followingText,
            selectedText: context.selectedText, bundleId: "test.editor", caretMoved: true)
        XCTAssertTrue(engine.matchesContext(context, bundleId: "test.editor"))
        let acceptance = try XCTUnwrap(engine.prepareAcceptance(nextWord: false))
        XCTAssertEqual(acceptance.replacement(in: snapshot)?.result.text, "Check spelling and reeplacement.")
        XCTAssertNil(acceptance.replacement(in: TextInputSnapshot(identity: 42, text: text,
            selection: NSRange(location: text.utf16.count, length: 0))))
        engine.dismiss()
    }

    @MainActor
    func testClickingValidWordsNeverCorrectsTheirPrefixesOrPredictsInsideThem() {
        let engine = CompletionEngine()
        for (before, after) in [("I", "llustrate the idea."), ("We need a", "bout ten."),
                                ("The", "refore we agree."), ("We", "ll done.")] {
            engine.onTextContextChanged(precedingText: before, followingText: after,
                                       bundleId: "test.editor", caretMoved: true)
            XCTAssertNil(engine.currentSuggestion)
            XCTAssertNil(engine.activeAutocorrect)
            XCTAssertFalse(engine.isGenerating)
        }
    }

    @MainActor
    func testWordCorrectionReappearsAfterMovingAwayAndBackAndHonoursSettings() {
        let defaults = UserDefaults(suiteName: "com.freetypist.quality.revisit-spelling.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        let engine = CompletionEngine(settings: settings)
        engine.onTextContextChanged(precedingText: "Check spee", followingText: "lling now.", bundleId: "test.editor")
        XCTAssertEqual(engine.activeAutocorrect?.correctedWord, "spelling")
        engine.onTextContextChanged(precedingText: "Check speelling no", followingText: "w.", bundleId: "test.editor")
        XCTAssertNil(engine.activeAutocorrect)
        engine.onTextContextChanged(precedingText: "Check spee", followingText: "lling now.", bundleId: "test.editor")
        XCTAssertEqual(engine.activeAutocorrect?.correctedWord, "spelling")
        settings.showSuggestedTypoFixes = false
        engine.onTextContextChanged(precedingText: "Check spee", followingText: "lling now.",
                                   bundleId: "test.editor", caretMoved: true)
        XCTAssertNil(engine.currentSuggestion)
    }

    @MainActor
    func testEarlierMistakesAreOfferedTogetherAtSentenceEnd() async throws {
        let defaults = UserDefaults(suiteName: "com.freetypist.quality.paragraph.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        settings.debounceMs = 0
        let engine = CompletionEngine(settings: settings)
        for ending in [".", ". "] {
            let text = "👩🏽‍💻 Check aactual reeplacement and speelling in this sentencee please\(ending)"
            engine.onTextContextChanged(precedingText: text, appName: "TextEdit", bundleId: "com.apple.TextEdit")
            try await Task.sleep(for: .milliseconds(30))
            let correction = try XCTUnwrap(engine.paragraphSpellingSuggestion)
            XCTAssertEqual(correction.count, 4)
            let accepted = try XCTUnwrap(engine.prepareAcceptance(nextWord: false))
            XCTAssertTrue(accepted.checksParagraph)
            let context = TextEditingContext(text: text, selection: NSRange(location: text.utf16.count, length: 0))
            let updated = context.replacingSelection(with: accepted.text, deleteBackwardsCount: accepted.deleteCount)
            XCTAssertEqual(updated.text, "👩🏽‍💻 Check actual replacement and spelling in this sentence please\(ending)")
            XCTAssertEqual(updated.selection.location, updated.text.utf16.count)
            engine.commitAcceptance(accepted)
            XCTAssertNil(engine.paragraphSpellingSuggestion)
        }
    }

    @MainActor
    func testParagraphOfferHonoursAutocorrectSettingAndCancelsWithChangedDraft() async throws {
        let defaults = UserDefaults(suiteName: "com.freetypist.quality.paragraph-cancel.\(UUID().uuidString)")!
        let settings = AppSettings(defaults: defaults)
        settings.debounceMs = 20
        settings.showSuggestedTypoFixes = false
        let engine = CompletionEngine(settings: settings)
        engine.onTextContextChanged(precedingText: "Check speelling please.", bundleId: "test.editor")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(engine.paragraphSpellingSuggestion)
        settings.showSuggestedTypoFixes = true
        engine.onTextContextChanged(precedingText: "Check speelling please.", bundleId: "test.editor")
        engine.onTextContextChanged(precedingText: "A new correct sentence.", bundleId: "test.editor")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(engine.paragraphSpellingSuggestion)
        XCTAssertNil(engine.currentSuggestion)
        engine.dismiss()
    }

    @MainActor
    func testNewlineStillRecordsWritingWithoutRequestingAnotherSentence() async throws {
        let settings = AppSettings.shared
        settings.isEnabled = true
        settings.recordWritingForPersonalization = true
        settings.recordUnacceptedWriting = true
        settings.debounceMs = 0
        let learning = LearningEngine(storageURL: AppStorage.directory.appendingPathComponent(UUID().uuidString))
        let engine = CompletionEngine(settings: settings, learning: learning)
        engine.onTextContextChanged(precedingText: "We can finish the project tomorrow.\n",
                                    appName: "TextEdit", bundleId: "com.apple.TextEdit")
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(learning.historyRecords.count, 1)
        XCTAssertNil(engine.currentSuggestion)
        XCTAssertFalse(engine.isGenerating)
        engine.dismiss()
    }
    @MainActor
    func testPlaygroundDoesNotTrainOnItsOwnAcceptedOutput() {
        let learning = LearningEngine(storageURL: AppStorage.directory.appendingPathComponent(UUID().uuidString))
        AppSettings.shared.recordWritingForPersonalization = true
        AppSettings.shared.recordUnacceptedWriting = true
        learning.recordAcceptedCompletion(precedingText: "Thank you for ",
                                          acceptedText: "giving me the screenshot of all the apps.",
                                          appName: "FreeTypist Playground", bundleId: "com.freetypist.playground")
        learning.recordPassiveTyping(text: "Thank you for giving me the screenshot of all the apps.",
                                     appName: "FreeTypist Playground", bundleId: "com.freetypist.playground")
        XCTAssertTrue(learning.historyRecords.isEmpty)
        XCTAssertNil(learning.predictFromLearnedHistory(precedingText: "Thank you for ", strength: .strong))
    }

    @MainActor
    func testUnrelatedHistoryIsNotUsedAsWritingContext() {
        let learning = LearningEngine(storageURL: AppStorage.directory.appendingPathComponent(UUID().uuidString))
        learning.trainOnCustomCorpus("We should maybe see if Cotypist is enabled and disable the other app.")
        XCTAssertTrue(learning.relevantWritingSamples(for: "Thank you for ", appBundleId: "com.freetypist.playground",
                                                      domain: nil, strength: .strong).isEmpty)
    }

    @MainActor
    func testRealModelRepeatedAcceptance() async throws {
        guard let modelPath = ProcessInfo.processInfo.environment["FREETYPIST_QA_MODEL"] else {
            throw XCTSkip("Set FREETYPIST_QA_MODEL to run the actual local model.")
        }
        let settings = AppSettings.shared
        settings.activeProvider = .localEmbedded
        settings.personalizationStrength = .strong
        settings.readSurroundingWindowText = false
        settings.trackCrossAppContext = false
        settings.useClipboardContext = false
        settings.includeSystemAndUserMetadata = false
        settings.debounceMs = 80
        settings.completionLength = .long
        settings.batteryOnlyOnDemand = false
        settings.isEnabled = true
        let service = LocalInferenceService.shared
        service.serverPort = 58866
        service.startServer(for: modelPath)
        defer { service.stopServer() }
        for _ in 0..<600 {
            if service.isServerRunning { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(service.isServerRunning, service.serverStatus)
        guard service.isServerRunning else { return }
        // Seed the kind of unrelated history shown in the report, without reading user data.
        let learning = LearningEngine(storageURL: AppStorage.directory.appendingPathComponent(UUID().uuidString))
        learning.trainOnCustomCorpus("We should maybe see if Cotypist is enabled and disable the other app.")
        for seed in ["Thank you for ", "I think we should ", "The replacement now works ", "thanks for getting back to "] {
            let engine = CompletionEngine(settings: settings, learning: learning,
                                          provider: EmbeddedLocalProvider(allowFallback: false))
            var text = seed
            var acceptedCount = 0
            for step in 0..<6 {
                let start = Date()
                // The ambiguous draft may correctly suppress an automatic guess.
                // Ask explicitly for its first continuation, then type normally.
                engine.onTextContextChanged(precedingText: text, appName: "FreeTypist Playground",
                    bundleId: "com.freetypist.playground", force: step == 0 && seed == "I think we should ")
                for _ in 0..<200 {
                    if engine.currentSuggestion != nil { break }
                    if Date().timeIntervalSince(start) > 0.3 && !engine.isGenerating { break }
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
                guard let suggestion = engine.currentSuggestion else { break }
                XCTAssertEqual(suggestion.replacementLength, 0, "A model completion must not be recorrected: \(text)")
                XCTAssertFalse(suggestion.fullText.lowercased().contains("cotypist"))
                XCTAssertFalse(suggestion.fullText.lowercased().contains("screenshot"))
                for shortcut in ["btw", "fyi", "lmk", "eod", "tl;dr", "wfh"] {
                    XCTAssertFalse(suggestion.fullText.contains(shortcut), "Shortcut list leaked into generated text")
                }
                if step == 0 && seed == "Thank you for " {
                    XCTAssertFalse(suggestion.fullText.trimmingCharacters(in: .whitespaces).hasPrefix("I "),
                                   "The model replied rather than completing the sentence")
                }
                let input = TextEditingContext(text: text, selection: NSRange(location: text.utf16.count, length: 0))
                XCTAssertTrue(engine.matchesContext(input, bundleId: "com.freetypist.playground"))
                let accepted = try XCTUnwrap(engine.prepareAcceptance(nextWord: false))
                let updated = input.replacingSelection(with: accepted.text, deleteBackwardsCount: accepted.deleteCount)
                engine.commitAcceptance(accepted)
                text = updated.text
                acceptedCount += 1
                print("REAL MODEL step \(step + 1): \(String(format: "%.0f", Date().timeIntervalSince(start) * 1000)) ms; \(text)")
            }
            XCTAssertGreaterThan(acceptedCount, 0, "No completion for \(seed)")
            engine.dismiss()
        }
        let pause = PromptContext(precedingText: "i find its not the best suggestions tbh - ", isAutomatic: true)
        let progress = StreamObservations()
        let (result, _) = try await EmbeddedLocalProvider(allowFallback: false)
            .complete(context: pause, settings: settings) { text, ms in await progress.record(text, ms) }
        let observed = await progress.values
        for value in observed.map(\.0) + [result] {
            XCTAssertFalse(value.lowercased().contains("please review"))
            XCTAssertFalse(value.lowercased().contains("matter of time"))
            XCTAssertFalse(value.lowercased().hasPrefix("yes"))
        }
        print("REAL PAUSE: \(result.isEmpty ? "withheld" : result)")
        for seed in ["The navbar needs to ", "The CSS navbar needs to ", "The async function returns ", "The React component should ",
                     "I ", "The code works. "] {
            let progress = StreamObservations()
            let context = PromptContext(precedingText: seed, appName: "TextEdit",
                                        bundleIdentifier: "com.apple.TextEdit", maxWords: 7)
            let (completion, latency) = try await EmbeddedLocalProvider(allowFallback: false)
                .complete(context: context, settings: settings) { text, milliseconds in
                    await progress.record(text, milliseconds)
                }
            let observations = await progress.values
            XCTAssertFalse(completion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, seed)
            XCTAssertFalse(observations.isEmpty, "Expected streamed words for \(seed)")
            XCTAssertFalse(completion.lowercased().contains("nabber"))
            if seed == "I " { XCTAssertFalse(completion.hasPrefix("I'm")) }
            print("REAL STREAM first \(observations.first?.1 ?? -1) ms / final \(latency) ms: \(seed)\(completion)")
        }
        // These are actual grammar, tokenizer and model requests, not a fake
        // provider returning the expected suffix.
        for (seed, expectedStart) in [
            ("We need to improve the perform", "ance"),
            ("Can you send me the docum", "ent"),
            ("Please send the\ndocum", "ent"),
            ("The navigation menu should be respons", "ive"),
            ("The navbar needs to", " "),
            ("Please let me know if you", " "),
            ("The build passed.", " ")
        ] {
            let context = PromptContext(precedingText: seed, appName: "TextEdit", maxWords: 7)
            let progress = StreamObservations()
            let (text, latency) = try await EmbeddedLocalProvider(allowFallback: false)
                .complete(context: context, settings: settings) { partial, ms in await progress.record(partial, ms) }
            XCTAssertTrue(text.hasPrefix(expectedStart), "\(seed) + \(text)")
            XCTAssertFalse(text.trimmingCharacters(in: .whitespaces).isEmpty, seed)
            let joined = seed + text
            for leaked in ["as an ai", "your next command", "continue the draft", "provide the story"] {
                XCTAssertFalse(joined.lowercased().contains(leaked), joined)
            }
            let observed = await progress.values
            for (partial, _) in observed {
                XCTAssertTrue(partial.hasPrefix(expectedStart), "Unsafe streamed word boundary: \(seed) + \(partial)")
            }
            print("REAL NO-SPACE first \(observed.first?.1 ?? -1) ms / final \(latency) ms: \(joined)")
        }
    }
}

private actor StreamObservations {
    var values: [(String, Int)] = []
    func record(_ text: String, _ milliseconds: Int) { values.append((text, milliseconds)) }
}
