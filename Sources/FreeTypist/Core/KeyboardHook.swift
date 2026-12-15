import Cocoa
import Carbon
import Combine

@MainActor
public final class KeyboardHook {
    public static let shared = KeyboardHook()

    private var eventTap: KeyboardEventTap?
    private var suggestionObserver: AnyCancellable?
    private var workspaceObserver: NSObjectProtocol?
    var isMonitoring: Bool { eventTap != nil || workspaceObserver != nil }
    public var isRunning: Bool { eventTap?.isRunning == true }
    private var lastFieldHash: UInt?
    private var sentenceCorrectionInProgress = false
    private var contextRefreshTask: Task<Void, Never>?

    private init() {}

    public func start() {
        setupWorkspaceObserver()
        guard !isRunning, AccessibilityService.isAccessibilityGranted() else { return }
        eventTap?.stop()
        eventTap = KeyboardEventTap { [weak self] input in
            self?.handle(input) ?? false
        }
        suggestionObserver = GhostOverlayPanel.shared.$showingSuggestion
            .sink { [weak eventTap] in eventTap?.setHasSuggestion($0) }
    }

    private func setupWorkspaceObserver() {
        guard workspaceObserver == nil else { return }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                AccessibilityService.shared.cancelPendingInsertion()
                self?.resetContext()
                if AppSettings.shared.pausedAppBundleId != nil {
                    AppSettings.shared.pausedAppBundleId = nil
                }
            }
        }
    }

    private func resetContext() {
        contextRefreshTask?.cancel()
        lastFieldHash = nil
        ReplacementFeedback.shared.clear()
        CompletionEngine.shared.dismiss()
        GhostOverlayPanel.shared.invalidateCaretPosition()
    }

    public func stop() {
        contextRefreshTask?.cancel()
        GhostOverlayPanel.shared.invalidateCaretPosition()
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceObserver = nil
        }
        suggestionObserver = nil
        eventTap?.stop()
        eventTap = nil
    }

    private func handle(_ input: KeyboardInput) -> Bool {
        if input == .pointerDown {
            resetContext()
            return false
        }
        let front = NSWorkspace.shared.frontmostApplication
        let frontBundleId = front?.bundleIdentifier
        if front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            || frontBundleId == "com.freetypist.app"
            || (frontBundleId != nil && frontBundleId == Bundle.main.bundleIdentifier) {
            contextRefreshTask?.cancel()
            return false
        }
        let settings = AppSettings.shared
        guard settings.isEnabled, !IsSecureEventInputEnabled(),
              !settings.isAppExcluded(bundleIdentifier: frontBundleId) else {
            resetContext()
            return false
        }

        contextRefreshTask?.cancel()
        ReplacementFeedback.shared.clear()
        let engine = CompletionEngine.shared
        switch input {
        case .pointerDown: break
        case .pointerUp:
            // Read the selection after the destination app handles the click or drag.
            scheduleContextRefresh(caretMoved: true)
        case .dismiss:
            engine.dismiss()
        case let .refresh(caretMoved, dismiss):
            if dismiss { engine.dismiss() }
            scheduleContextRefresh(caretMoved: caretMoved)
        case let .requestCompletion(repeating):
            if settings.requestCompletionShortcutEnabled {
                return repeating || requestCompletionFromContext(force: true)
            }
            engine.dismiss()
        case let .checkParagraph(repeating):
            if settings.paragraphSpellingShortcutEnabled, repeating || checkParagraphSpelling() { return true }
            engine.dismiss()
        case let .accept(nextWord, backtick):
            if !GhostOverlayPanel.shared.showingSuggestion
                || (!backtick && settings.rule(for: frontBundleId)?.disableTabKey == true) {
                engine.dismiss()
                return false
            }
            return handleSuggestionAcceptance(nextWord: nextWord)
        case .escape:
            // Do not learn from an old suggestion if the field or caret changed.
            guard GhostOverlayPanel.shared.showingSuggestion, settings.escapeBehavior != .passToApp,
                  let (_, snapshot) = AccessibilityService.shared.captureTextTarget(),
                  snapshot.identity == lastFieldHash,
                  engine.matchesContext(snapshot.context, bundleId: frontBundleId) else {
                engine.dismiss()
                return false
            }
            return engine.handleEscape()
        }
        return false
    }

    private func scheduleContextRefresh(caretMoved: Bool = false) {
        contextRefreshTask?.cancel()
        let inputTime = ContinuousClock.now
        // Hide the old position immediately. Keep the stream so matching
        // keystrokes can advance it once the editor confirms the new caret.
        GhostOverlayPanel.shared.invalidateCaretPosition()
        contextRefreshTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            CompletionEngine.shared.cancelPendingPrediction()
            do { try await Task.sleep(until: inputTime + .milliseconds(25), clock: .continuous) } catch { return }
            guard !Task.isCancelled, !AccessibilityService.shared.isPerformingSyntheticInsertion else { return }
            self?.requestCompletionFromContext(caretMoved: caretMoved, inputTime: inputTime)
            // Some editors publish the new AX selection after the mouse-up or
            // arrow event. Give a missed word one more read, cancelled on input.
            if caretMoved, CompletionEngine.shared.currentSuggestion == nil {
                do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.requestCompletionFromContext(caretMoved: true, inputTime: inputTime)
            }
        }
    }

    @MainActor
    private func handleSuggestionAcceptance(nextWord: Bool) -> Bool {
        let service = AccessibilityService.shared
        let engine = CompletionEngine.shared
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard !service.isPerformingSyntheticInsertion,
              let (target, snapshot) = service.captureTextTarget(),
              snapshot.identity == lastFieldHash, engine.matchesContext(snapshot.context, bundleId: bundle),
              let acceptance = engine.prepareAcceptance(nextWord: nextWord),
              let edit = acceptance.replacement(in: snapshot) else {
            engine.dismiss()
            return false
        }
        let paragraph = acceptance.checksParagraph ? engine.paragraphCorrection(in: snapshot) : nil
        guard !acceptance.checksParagraph || paragraph?.edit.result == edit.result else { engine.dismiss(); return false }
        contextRefreshTask?.cancel()
        Task { @MainActor in
            let result: TextReplacementResult
            // The writer deliberately changes the selection. Stop checking
            // the old one, after the tap has returned the shortcut decision.
            GhostOverlayPanel.shared.hideOverlay()
            if let paragraph { result = await service.apply(paragraph, to: target) }
            else { result = await service.apply(edit, to: target) }
            if result == .applied {
                engine.commitAcceptance(acceptance)
                MenuBarController.shared.rebuildMenu()
                // The swallowed Tab produces no ordinary key event to request the next completion.
                let revisited = acceptance.replacementRange.map { NSMaxRange($0) >= snapshot.selection.location } ?? false
                self.scheduleContextRefresh(caretMoved: revisited)
            } else {
                engine.dismiss()
                if result == .unsupported {
                    ReplacementFeedback.shared.show("This field could not confirm the replacement. Check the text before continuing.")
                }
            }
        }
        return true
    }

    @MainActor
    @discardableResult
    func checkParagraphSpelling() -> Bool {
        let settings = AppSettings.shared
        let service = AccessibilityService.shared
        let bundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard settings.isEnabled, !sentenceCorrectionInProgress, !IsSecureEventInputEnabled(),
              !settings.isAppExcluded(bundleIdentifier: bundle),
              settings.rule(for: bundle)?.disableAutocorrect != true,
              !service.isPerformingSyntheticInsertion,
              let caret = service.getCurrentCaretInfo(),
              !SecretSanitizer.isPrivateWindow(caret.windowTitle),
              let (target, snapshot) = service.captureTextTarget(),
              snapshot.identity == caret.elementHash,
              let correction = SentenceSpellingCorrector.correction(in: snapshot,
                  ignoredWords: settings.rememberedSpellings,
                  feedback: settings.activeSpellingFeedback) else { return false }
        CompletionEngine.shared.dismiss()
        if caret.hasValidCaretRect {
            GhostOverlayPanel.shared.updatePosition(caret)
        }
        sentenceCorrectionInProgress = true
        Task { @MainActor in
            defer { self.sentenceCorrectionInProgress = false }
            let result = await service.apply(correction, to: target)
            if result == .applied {
                if !settings.isAppRecordingExcluded(bundleIdentifier: bundle) {
                    settings.recordSpellingFeedback(correction.spellingPairs, accepted: true)
                }
                ReplacementFeedback.shared.show("Fixed \(correction.count) spelling \(correction.count == 1 ? "mistake" : "mistakes").")
            } else if result == .unsupported {
                ReplacementFeedback.shared.show("Spelling changes could not be verified in this field.")
            }
        }
        return true
    }

    @MainActor
    @discardableResult
    private func requestCompletionFromContext(caretMoved: Bool = false, force: Bool = false,
                                              inputTime: ContinuousClock.Instant = .now) -> Bool {
        let settings = AppSettings.shared
        let service = AccessibilityService.shared
        guard !service.isPerformingSyntheticInsertion else { return false }
        // Acceptance needs a readable snapshot. Never reconstruct an inaccessible
        // field by buffering raw keystrokes, including in secure inputs.
        guard isRunning, settings.isEnabled, !IsSecureEventInputEnabled(),
              !settings.isAppExcluded(bundleIdentifier: NSWorkspace.shared.frontmostApplication?.bundleIdentifier),
              let caretInfo = service.getCurrentCaretInfo(), caretInfo.hasValidCaretRect,
              !SecretSanitizer.isPrivateWindow(caretInfo.windowTitle) else {
            lastFieldHash = nil
            GhostOverlayPanel.shared.invalidateCaretPosition()
            CompletionEngine.shared.dismiss()
            return false
        }

        if lastFieldHash != caretInfo.elementHash { CompletionEngine.shared.dismiss() }
        lastFieldHash = caretInfo.elementHash

        CompletionEngine.shared.onTextContextChanged(
            precedingText: caretInfo.precedingText,
            followingText: caretInfo.followingText,
            selectedText: caretInfo.selectedText,
            appName: caretInfo.appName,
            bundleId: caretInfo.bundleId,
            domain: caretInfo.domain,
            windowTitle: caretInfo.windowTitle,
            caretMoved: caretMoved,
            force: force,
            inputTime: inputTime
        )
        GhostOverlayPanel.shared.updatePosition(caretInfo)
        return true
    }
}
