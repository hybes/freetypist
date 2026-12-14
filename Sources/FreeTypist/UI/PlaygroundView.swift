import AppKit
import SwiftUI

/// Custom AppKit NSTextView that renders pixel-perfect inline ghost text right at the cursor
/// and intercepts Tab, Option+Tab / `, and Escape.
public final class GhostAwareNSTextView: NSTextView {
    public var ghostSuggestion: String = "" {
        didSet { needsDisplay = true }
    }
    public var hasInterceptableAction: Bool = false
    public var ghostOpacity: Double = 0.65 {
        didSet { needsDisplay = true }
    }
    public var onTabAcceptFull: (() -> Bool)?
    public var onAcceptNextWord: (() -> Bool)?
    public var onEscapeDismiss: (() -> Bool)?
    public var paragraphSpellingShortcutEnabled = true
    public var spellingSettings: AppSettings = .shared
    public var onRequest: (() -> Void)?
    public var onSentenceCorrected: ((Int) -> Void)?

    public override func keyDown(with event: NSEvent) {
        guard !hasMarkedText() else { super.keyDown(with: event); return }
        ReplacementFeedback.shared.clear()
        let keyCode = event.keyCode
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let active = !ghostSuggestion.isEmpty || hasInterceptableAction
        if WritingShortcut.requestsCompletion(keyCode: keyCode, modifiers: flags),
           !event.isARepeat, spellingSettings.isEnabled, spellingSettings.requestCompletionShortcutEnabled,
           let onRequest {
            onRequest()
            return
        }
        if WritingShortcut.checksParagraph(keyCode: keyCode, modifiers: flags),
           !event.isARepeat, paragraphSpellingShortcutEnabled,
           performSentenceSpellingCheck() {
            return
        }

        // Tab (keyCode 48)
        if keyCode == 48 && active && !flags.contains(.command) && !flags.contains(.control) {
            if flags.contains(.option) || flags.contains(.shift) {
                if onAcceptNextWord?() == true { return }
            } else {
                if onTabAcceptFull?() == true { return }
            }
        }

        // Backtick ` (keyCode 50) - word/full shortcut when suggestion is active
        if keyCode == 50 && active && flags.isEmpty {
            if onAcceptNextWord?() == true { return }
        }

        // Escape (keyCode 53)
        if keyCode == 53 && active && flags.intersection([.command, .control, .option, .shift]).isEmpty {
            if onEscapeDismiss?() == true { return }
        }

        super.keyDown(with: event)
    }

    @discardableResult
    func performSentenceSpellingCheck() -> Bool {
        guard paragraphSpellingShortcutEnabled, !hasMarkedText() else { return false }
        let snapshot = TextInputSnapshot(identity: UInt(bitPattern: ObjectIdentifier(self)),
                                         text: string, selection: selectedRange())
        guard let correction = SentenceSpellingCorrector.correction(in: snapshot,
            ignoredWords: spellingSettings.rememberedSpellings,
            feedback: spellingSettings.activeSpellingFeedback) else { return false }
        insertText(correction.edit.insertion, replacementRange: correction.edit.range)
        guard string == correction.edit.result.text else { return false }
        setSelectedRange(correction.edit.result.selection)
        spellingSettings.recordSpellingFeedback(correction.spellingPairs, accepted: true)
        onSentenceCorrected?(correction.count)
        ReplacementFeedback.shared.show("Fixed \(correction.count) spelling \(correction.count == 1 ? "mistake" : "mistakes").")
        return true
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        guard !ghostSuggestion.isEmpty,
              let layoutManager = self.layoutManager,
              let textContainer = self.textContainer else {
            return
        }

        let selRange = self.selectedRange()
        guard selRange.length == 0 else { return }

        let nsStr = self.string as NSString
        let cursorIndex = min(selRange.location, nsStr.length)

        var glyphRect: NSRect = .zero
        if nsStr.length == 0 {
            glyphRect = NSRect(x: textContainerInset.width + 5, y: textContainerInset.height, width: 0, height: 18)
        } else if cursorIndex > 0 {
            let charIdx = cursorIndex - 1
            let glyphIdx = layoutManager.glyphIndexForCharacter(at: charIdx)
            let rect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIdx, length: 1), in: textContainer)
            if nsStr.character(at: charIdx) == 10 { // newline
                glyphRect = NSRect(
                    x: textContainerInset.width + 5,
                    y: rect.maxY + textContainerInset.height,
                    width: 0,
                    height: rect.height
                )
            } else {
                glyphRect = NSRect(
                    x: rect.maxX + textContainerInset.width,
                    y: rect.minY + textContainerInset.height,
                    width: 0,
                    height: rect.height
                )
            }
        } else {
            glyphRect = NSRect(x: textContainerInset.width + 5, y: textContainerInset.height, width: 0, height: 18)
        }

        let fontToUse = self.font ?? NSFont.systemFont(ofSize: 15)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: fontToUse,
            .foregroundColor: NSColor(spellingSettings.ghostTextColorPreset.swiftUIColor).withAlphaComponent(CGFloat(ghostOpacity))
        ]

        // Leave existing mid-line text legible. The action bar presents that continuation.
        if cursorIndex < nsStr.length, nsStr.character(at: cursorIndex) != 10 { return }
        let drawPoint = NSPoint(x: glyphRect.origin.x, y: glyphRect.origin.y)
        let singleLineGhost = ghostSuggestion.components(separatedBy: .newlines).first ?? ghostSuggestion
        (singleLineGhost as NSString).draw(at: drawPoint, withAttributes: attrs)
    }
}

public struct PlaygroundEditorRepresentable: NSViewRepresentable {
    @Binding public var text: String
    @Binding public var selection: NSRange
    public var ghostSuggestion: String
    public var hasInterceptableAction: Bool
    public var ghostOpacity: Double
    public var onTabAcceptFull: () -> Bool
    public var onAcceptNextWord: () -> Bool
    public var onEscapeDismiss: () -> Bool
    public var paragraphSpellingShortcutEnabled: Bool = true
    public var spellingSettings: AppSettings = .shared
    public var onRequest: (() -> Void)?
    public var onSentenceCorrected: ((Int) -> Void)?

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = GhostAwareNSTextView()
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.font = NSFont.systemFont(ofSize: 18)
        textView.setAccessibilityLabel("Playground text")
        textView.textColor = NSColor.labelColor
        textView.backgroundColor = NSColor.textBackgroundColor
        textView.textContainerInset = NSSize(width: 20, height: 22)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = context.coordinator

        textView.string = text
        textView.setSelectedRange(selection)
        if textView.selectedRange() != selection { textView.setSelectedRange(selection) }
        textView.ghostSuggestion = ghostSuggestion
        textView.hasInterceptableAction = hasInterceptableAction
        textView.ghostOpacity = ghostOpacity
        textView.onTabAcceptFull = onTabAcceptFull
        textView.onAcceptNextWord = onAcceptNextWord
        textView.onEscapeDismiss = onEscapeDismiss
        textView.paragraphSpellingShortcutEnabled = paragraphSpellingShortcutEnabled
        textView.spellingSettings = spellingSettings
        textView.onRequest = onRequest
        textView.onSentenceCorrected = onSentenceCorrected

        scrollView.documentView = textView
        return scrollView
    }

    public func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? GhostAwareNSTextView else { return }
        context.coordinator.parent = self
        context.coordinator.isUpdating = true
        defer { context.coordinator.isUpdating = false }

        if textView.string != text {
            textView.insertText(text, replacementRange: NSRange(location: 0, length: (textView.string as NSString).length))
        }
        if textView.selectedRange() != selection { textView.setSelectedRange(selection) }
        textView.ghostSuggestion = ghostSuggestion
        textView.hasInterceptableAction = hasInterceptableAction
        textView.ghostOpacity = ghostOpacity
        textView.onTabAcceptFull = onTabAcceptFull
        textView.onAcceptNextWord = onAcceptNextWord
        textView.onEscapeDismiss = onEscapeDismiss
        textView.paragraphSpellingShortcutEnabled = paragraphSpellingShortcutEnabled
        textView.spellingSettings = spellingSettings
        textView.onRequest = onRequest
        textView.onSentenceCorrected = onSentenceCorrected
        textView.needsDisplay = true
    }

    public final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PlaygroundEditorRepresentable
        var isUpdating = false

        init(_ parent: PlaygroundEditorRepresentable) {
            self.parent = parent
        }

        public func textDidChange(_ notification: Notification) {
            guard !isUpdating, let tv = notification.object as? NSTextView else { return }
            parent.selection = tv.selectedRange()
            let newStr = tv.string
            if parent.text != newStr {
                parent.text = newStr
            }
            tv.needsDisplay = true
        }

        public func textViewDidChangeSelection(_ notification: Notification) {
            guard !isUpdating, let tv = notification.object as? NSTextView else { return }
            if parent.selection != tv.selectedRange() { parent.selection = tv.selectedRange() }
            tv.needsDisplay = true
        }
    }
}

final class PlaygroundDraft: ObservableObject {
    @Published var text = "Thank you for "
    @Published var selection = NSRange(location: 14, length: 0)
}

public struct PlaygroundView: View {
    @ObservedObject private var replacementFeedback = ReplacementFeedback.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var models = LocalModelManager.shared
    @ObservedObject private var service = LocalInferenceService.shared
    @ObservedObject private var ollama = OllamaStatus.shared
    @ObservedObject private var draft: PlaygroundDraft
    @StateObject private var engine = CompletionEngine()
    private let isSetup: Bool
    private let onAccepted: (() -> Void)?

    private var inputText: String {
        get { draft.text }
        nonmutating set { draft.text = newValue }
    }
    private var selection: NSRange {
        get { draft.selection }
        nonmutating set { draft.selection = newValue }
    }
    private var editorContext: TextEditingContext { TextEditingContext(text: inputText, selection: selection) }
    private var suggestion: String {
        guard engine.currentSuggestion?.replacementLength == 0 else { return "" }
        return engine.currentSuggestion?.remainingText ?? ""
    }
    private var ready: Bool { engine.currentSuggestion != nil }

    init(draft: PlaygroundDraft, isSetup: Bool = false, onAccepted: (() -> Void)? = nil) {
        self.draft = draft
        self.isSetup = isSetup
        self.onAccepted = onAccepted
    }

    private var source: String {
        if !settings.isEnabled || settings.isAppExcluded(bundleIdentifier: "com.freetypist.playground") { return "Paused" }
        if engine.currentSuggestion?.providerName == AIProviderType.mock.rawValue {
            return ollama.fallbackReason == nil ? "Built-in predictor" : "Built-in predictor · Ollama unavailable"
        }
        switch settings.activeProvider {
        case .localEmbedded:
            if service.isStarting { return "Loading \(models.selectedModel.name)…" }
            return service.isServerRunning ? models.selectedModel.name : "Built-in predictor"
        case .mock: return "Built-in predictor"
        case .ollama, .tailscale:
            if ollama.fallbackReason != nil { return "Built-in predictor · Ollama unavailable" }
            let host = settings.activeProvider == .tailscale ? settings.tailscalePeerName : "This Mac"
            return "\(settings.modelName) · \(host)"
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: settings.activeProvider == .tailscale ? "network" : "desktopcomputer")
                    .foregroundStyle(.secondary)
                Text(source).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                if engine.isGenerating && !ready { ProgressView().controlSize(.small) }
                if ready && engine.lastLatencyMs > 0 {
                    Text("\(engine.lastLatencyMs) ms").monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                Menu("Examples") {
                    Button("Reply") { load("Thank you for ") }
                    Button("Follow-up") { load("Just wanted to follow ") }
                    Button("Spelling") { load("I definately ") }
                    Button("Emoji") { load("All set :rocket") }
                    Button("Date") { load("Today is /date") }
                }.fixedSize()
                Button("Clear", systemImage: "trash") { load("") }
                    .labelStyle(.iconOnly).help("Clear").disabled(inputText.isEmpty)
            }
            VStack(alignment: .leading, spacing: 0) {
                PlaygroundEditorRepresentable(
                    text: $draft.text, selection: $draft.selection, ghostSuggestion: suggestion,
                    hasInterceptableAction: ready, ghostOpacity: settings.ghostTextOpacity,
                    onTabAcceptFull: acceptFull, onAcceptNextWord: acceptWord,
                    onEscapeDismiss: { rejectSuggestion(honourEscapeBehaviour: true) },
                    paragraphSpellingShortcutEnabled: settings.isEnabled && settings.paragraphSpellingShortcutEnabled,
                    spellingSettings: settings, onRequest: { generateSuggestion(for: inputText, force: true) },
                    onSentenceCorrected: { _ in engine.dismiss() }
                )
                .frame(minHeight: 140, maxHeight: .infinity)
                .onChange(of: editorContext) { old, new in
                    generateSuggestion(for: new.text, caretMoved: old.text == new.text)
                }
                HStack(spacing: 8) { contextualActions; Spacer(minLength: 0) }
                    .font(.callout).controlSize(.small).lineLimit(1)
                    .frame(minHeight: 26).padding(.horizontal, 18).padding(.bottom, 12)
                Divider()
                HStack(spacing: 12) {
                    Button("Dismiss  Esc") { rejectSuggestion() }.disabled(!ready && engine.activeSynonyms.isEmpty)
                    Spacer()
                    if !ready {
                        Button("Suggest") { generateSuggestion(for: inputText, force: true) }
                            .disabled(!settings.isEnabled || inputText.isEmpty || engine.isGenerating)
                    } else if !suggestion.isEmpty {
                        Button("Next Word  ⌥⇥") { acceptWord() }
                    }
                    Button("Accept  ⇥") { acceptFull() }.buttonStyle(.borderedProminent).disabled(!ready)
                }.padding(14).background(Color(nsColor: .controlBackgroundColor))
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.quaternary))
            if !isSetup {
                HStack(spacing: 18) {
                    CompletionLengthPicker().fixedSize()
                    Spacer()
                    if settings.activeProvider != .tailscale {
                        Picker("Tone", selection: $settings.selectedTone) {
                            ForEach(TonePreset.allCases) { tone in Text(tone.rawValue).tag(tone) }
                        }.fixedSize()
                    }
                }
            }
        }
        .padding(isSetup ? 0 : 24)
        .onAppear { refreshLocalSuggestion() }
        .onChange(of: settings.isEnabled) { _, enabled in if enabled { refreshLocalSuggestion() } }
        .onChange(of: service.isServerRunning) { _, ready in
            if ready && settings.activeProvider == .localEmbedded {
                engine.dismiss()
                refreshLocalSuggestion()
            }
        }
        .onChange(of: settings.selectedTone) { _, _ in refreshLocalSuggestion() }
        .onChange(of: settings.completionLength) { _, _ in refreshLocalSuggestion() }
        .onDisappear { engine.dismiss() }
    }

    @ViewBuilder private var contextualActions: some View {
        if let message = replacementFeedback.message ?? engine.lastError {
            Text(message).foregroundStyle(.secondary)
        } else if let paragraph = engine.paragraphSpellingSuggestion {
            Text("Fix \(paragraph.count) spelling \(paragraph.count == 1 ? "mistake" : "mistakes")")
        } else if let typo = engine.activeAutocorrect {
            Text(typo.misspelledWord).strikethrough().foregroundStyle(.secondary)
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            Text(typo.correctedWord).fontWeight(.medium)
        } else if !engine.activeEmojiCandidates.isEmpty {
            ForEach(engine.activeEmojiCandidates.prefix(4)) { emoji in
                Button(emoji.emoji) { applyEmoji(emoji) }.help(emoji.shortcode)
            }
        } else if let item = engine.currentSuggestion, item.replacementLength > 0 {
            Text(item.remainingText).fontWeight(.medium)
        } else if !engine.activeSynonyms.isEmpty {
            ForEach(engine.activeSynonyms.prefix(4)) { item in
                Button(item.text) { replaceSelectedWithSynonym(item.text) }
            }
        } else if !editorContext.followingText.isEmpty && !suggestion.isEmpty {
            Text(suggestion).fontWeight(.medium)
        } else if !engine.activeWordAlternatives.isEmpty {
            Text("Alternatives").foregroundStyle(.secondary)
            ForEach(engine.activeWordAlternatives.prefix(2)) { item in
                Button(item.text.trimmingCharacters(in: .whitespaces)) { acceptAlternativeString(item.text) }
            }
        }
    }

    private func load(_ text: String) {
        inputText = text
        selection = NSRange(location: text.utf16.count, length: 0)
        if text.isEmpty { dismissSuggestion() }
        else { generateSuggestion(for: text, force: true) }
    }

    private func refreshLocalSuggestion() {
        guard settings.activeProvider != .tailscale else { return }
        generateSuggestion(for: inputText)
    }

    private func generateSuggestion(for text: String, force: Bool = false, caretMoved: Bool = false) {
        let context = TextEditingContext(text: text, selection: selection)
        engine.onTextContextChanged(
            precedingText: context.precedingText,
            followingText: context.followingText,
            selectedText: context.selectedText,
            appName: "FreeTypist Playground",
            bundleId: "com.freetypist.playground",
            caretMoved: caretMoved,
            force: force
        )
    }

    private func applyInsertion(_ insertion: String, deleteBackwardsCount: Int = 0) {
        let result = editorContext.replacingSelection(with: insertion, deleteBackwardsCount: deleteBackwardsCount)
        inputText = result.text
        selection = result.selection
        onAccepted?()
    }

    private func applyEmoji(_ candidate: EmojiCandidate) {
        applyInsertion(candidate.emoji, deleteBackwardsCount: candidate.replacementLength)
        StatsManager.shared.recordAccepted(text: candidate.emoji, appName: "FreeTypist Playground", source: "Autocorrect & Emoji")
        engine.dismiss()
    }

    @discardableResult
    private func acceptFull() -> Bool {
        guard engine.matchesContext(editorContext, bundleId: "com.freetypist.playground") else {
            engine.dismiss()
            return false
        }
        let snapshot = TextInputSnapshot(identity: 0, text: inputText, selection: selection)
        guard let accepted = engine.prepareAcceptance(nextWord: false),
              let edit = accepted.replacement(in: snapshot) else { return false }
        inputText = edit.result.text
        selection = edit.result.selection
        engine.commitAcceptance(accepted)
        onAccepted?()
        return true
    }

    @discardableResult
    private func acceptWord() -> Bool {
        guard engine.matchesContext(editorContext, bundleId: "com.freetypist.playground") else {
            engine.dismiss()
            return false
        }
        if (engine.currentSuggestion?.replacementLength ?? 0) > 0 {
            return acceptFull()
        } else if let word = engine.acceptNextWord() {
            applyInsertion(word)
            return true
        }
        return false
    }

    private func acceptAlternativeString(_ alternative: String) {
        guard let item = engine.activeWordAlternatives.first(where: { $0.text == alternative }),
              let accepted = engine.acceptAlternative(at: item.index) else { return }
        applyInsertion(accepted)
    }

    private func replaceSelectedWithSynonym(_ synonym: String) {
        guard !editorContext.selectedText.isEmpty else { return }
        applyInsertion(synonym)
        StatsManager.shared.recordAccepted(text: synonym, appName: "FreeTypist Playground", source: "Contextual Synonyms")
        engine.dismiss()
    }

    private func dismissSuggestion() {
        engine.dismiss()
    }

    @discardableResult
    private func rejectSuggestion(honourEscapeBehaviour: Bool = false) -> Bool {
        guard engine.matchesContext(editorContext, bundleId: "com.freetypist.playground") else {
            engine.dismiss()
            return false
        }
        if honourEscapeBehaviour && settings.escapeBehavior == .passToApp { return false }
        return engine.rejectCurrentSuggestion()
    }
}
