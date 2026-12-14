import Cocoa
import Carbon
import CoreGraphics
import Foundation

public final class KeyboardHook: @unchecked Sendable {
    public static let shared = KeyboardHook()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var workspaceObserver: NSObjectProtocol?
    var isMonitoring: Bool { eventTap != nil || workspaceObserver != nil }
    public var isRunning: Bool {
        guard let eventTap else { return false }
        return CGEvent.tapIsEnabled(tap: eventTap)
    }
    private var lastFieldHash: UInt?
    private var sentenceCorrectionInProgress = false
    private var contextRefreshTask: Task<Void, Never>?

    private init() {}

    private func trace(_ message: String) {
        guard ProcessInfo.processInfo.environment["FREETYPIST_DEBUG_KEYBOARD"] == "1" else { return }
        FileHandle.standardError.write(Data(("FreeTypist keyboard: " + message + "\n").utf8))
    }

    public func start() {
        setupWorkspaceObserver()
        if AccessibilityService.isAccessibilityGranted() { tryStartEventTap() }

        // PermissionManager owns authorisation monitoring and reconnects.
    }

    private func tryStartEventTap() {
        guard !isRunning else { return }
        if let source = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        eventTap = nil
        runLoopSource = nil

        let eventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue) | (1 << CGEventType.scrollWheel.rawValue)
        let observer = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { (proxy, type, event, refcon) -> Unmanaged<CGEvent>? in
                guard let refcon = refcon else {
                    return Unmanaged.passUnretained(event)
                }
                let hook = Unmanaged<KeyboardHook>.fromOpaque(refcon).takeUnretainedValue()
                return hook.handleEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: observer
        ) else {
            return
        }

        self.eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        print("FreeTypist: KeyboardHook event tap active.")
    }

    private func setupWorkspaceObserver() {
        guard workspaceObserver == nil else { return }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.lastFieldHash = nil
            self?.contextRefreshTask?.cancel()
            MainActor.assumeIsolated {
                AccessibilityService.shared.cancelPendingInsertion()
                ReplacementFeedback.shared.clear()
                CompletionEngine.shared.dismiss()
                GhostOverlayPanel.shared.invalidateCaretPosition()
            }
            if AppSettings.shared.pausedAppBundleId != nil {
                AppSettings.shared.pausedAppBundleId = nil
            }
        }
    }

    public func stop() {
        contextRefreshTask?.cancel()
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceObserver = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
        }
        eventTap = nil
        runLoopSource = nil
    }

    private func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyUp {
            return Unmanaged.passUnretained(event)
        }
        if type == .leftMouseUp {
            // Read the selection after the destination app handles the click or drag.
            if !isTypingInFreeTypist() { scheduleContextRefresh(caretMoved: true) }
            return Unmanaged.passUnretained(event)
        }
        if type == .leftMouseDown || type == .rightMouseDown || type == .scrollWheel {
            contextRefreshTask?.cancel()
            MainActor.assumeIsolated {
                AccessibilityService.shared.cancelPendingInsertion()
                ReplacementFeedback.shared.clear()
                CompletionEngine.shared.dismiss()
                GhostOverlayPanel.shared.invalidateCaretPosition()
            }
            lastFieldHash = nil
        }
        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }
        trace("Key event received")

        // Ignore synthetic keystrokes posted by AccessibilityService during replacements
        if event.getIntegerValueField(.eventSourceUserData) == AccessibilityService.syntheticEventMarker {
            return Unmanaged.passUnretained(event)
        }

        if isTypingInFreeTypist() {
            contextRefreshTask?.cancel()
            trace("Own application; using Playground controls")
            return Unmanaged.passUnretained(event)
        }

        let settings = AppSettings.shared
        let frontBundleId = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard settings.isEnabled, !IsSecureEventInputEnabled(),
              !settings.isAppExcluded(bundleIdentifier: frontBundleId) else {
            contextRefreshTask?.cancel()
            lastFieldHash = nil
            MainActor.assumeIsolated {
                CompletionEngine.shared.dismiss()
                GhostOverlayPanel.shared.invalidateCaretPosition()
            }
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let modifiers = NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue))
        let paragraphShortcut = settings.paragraphSpellingShortcutEnabled
            && WritingShortcut.checksParagraph(keyCode: UInt16(keyCode), modifiers: modifiers)
        let completionShortcut = settings.requestCompletionShortcutEnabled
            && WritingShortcut.requestsCompletion(keyCode: UInt16(keyCode), modifiers: modifiers)
        if (paragraphShortcut || completionShortcut) && event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return nil }
        MainActor.assumeIsolated {
            AccessibilityService.shared.cancelPendingInsertion()
            ReplacementFeedback.shared.clear()
        }
        // Sending a message or inserting a newline must never depend on a spelling check.
        if [36, 76].contains(keyCode) {
            contextRefreshTask?.cancel()
            MainActor.assumeIsolated { CompletionEngine.shared.dismiss() }
            return Unmanaged.passUnretained(event)
        }
        if completionShortcut {
            contextRefreshTask?.cancel()
            let handled = MainActor.assumeIsolated { requestCompletionFromContext(force: true) }
            return handled ? nil : Unmanaged.passUnretained(event)
        }
        if paragraphShortcut {
            contextRefreshTask?.cancel()
            let handled = MainActor.assumeIsolated { checkParagraphSpelling() }
            if handled { return nil }
        }
        let hasActiveSuggestion = hasSuggestion()
        let tabDisabledInApp = settings.rule(for: frontBundleId)?.disableTabKey ?? false

        // Tab accepts a suggestion; an unmodified backtick accepts its next word.
        let plainBacktick = keyCode == 50 && flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
        if ((keyCode == 48 && !tabDisabledInApp) || plainBacktick) && hasActiveSuggestion
            && !flags.contains(.maskCommand) && !flags.contains(.maskControl) {
            let handled = MainActor.assumeIsolated {
                handleSuggestionAcceptance(nextWord: flags.contains(.maskAlternate) || flags.contains(.maskShift) || plainBacktick)
            }
            return handled ? nil : Unmanaged.passUnretained(event)
        }

        // Keycode 53 = Escape
        if keyCode == 53 && hasActiveSuggestion,
           flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty,
           AppSettings.shared.escapeBehavior != .passToApp {
            contextRefreshTask?.cancel()
            let handled = MainActor.assumeIsolated {
                let engine = CompletionEngine.shared
                // Do not learn from an old suggestion if the field or caret
                // changed before its refresh arrived.
                guard let target = AccessibilityService.shared.captureTextTarget(), let snapshot = target.snapshot(),
                      snapshot.identity == lastFieldHash,
                      engine.matchesContext(snapshot.context, bundleId: frontBundleId) else {
                    engine.dismiss()
                    return false
                }
                return engine.handleEscape()
            }
            return handled ? nil : Unmanaged.passUnretained(event)
        }

        if keyCode == 53 || keyCode == 48 {
            // A Tab passed through to the app can focus a different field.
            // Never treat its existing text as newly typed input.
            contextRefreshTask?.cancel()
            MainActor.assumeIsolated { CompletionEngine.shared.dismiss() }
            return Unmanaged.passUnretained(event)
        }

        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            contextRefreshTask?.cancel()
            MainActor.assumeIsolated { CompletionEngine.shared.dismiss() }
            if [0, 6, 7, 9, 51, 123, 124, 125, 126].contains(keyCode) {
                scheduleContextRefresh(caretMoved: (123...126).contains(keyCode) || keyCode == 0)
            }
            return Unmanaged.passUnretained(event)
        }

        let navigationKey = (123...126).contains(keyCode) || [115, 116, 119, 121].contains(keyCode)
        scheduleContextRefresh(caretMoved: navigationKey)

        return Unmanaged.passUnretained(event)
    }

    private func scheduleContextRefresh(caretMoved: Bool = false) {
        contextRefreshTask?.cancel()
        let inputTime = ContinuousClock.now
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
              let target = service.captureTextTarget(), let snapshot = target.snapshot(),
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
              let target = service.captureTextTarget(), let snapshot = target.snapshot(),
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
        GhostOverlayPanel.shared.updatePosition(caretInfo)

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
        return true
    }

    private func isTypingInFreeTypist() -> Bool {
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return true
        }
        if let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier {
            return bid == Bundle.main.bundleIdentifier || bid == "com.freetypist.app"
        }
        return false
    }

    private func hasSuggestion() -> Bool {
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                let eng = CompletionEngine.shared
                return eng.currentSuggestion != nil || eng.activeAutocorrect != nil || eng.activeSlashCommand != nil || !eng.activeEmojiCandidates.isEmpty
            }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                let eng = CompletionEngine.shared
                return eng.currentSuggestion != nil || eng.activeAutocorrect != nil || eng.activeSlashCommand != nil || !eng.activeEmojiCandidates.isEmpty
            }
        }
    }
}
