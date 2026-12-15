import Cocoa
import os

/// Only commands that FreeTypist might consume need a decision before the
/// event goes to the editor. Never queue the CGEvent or the typed character.
enum KeyboardInput: Equatable, Sendable {
    case pointerDown, pointerUp, dismiss
    case refresh(caretMoved: Bool, dismiss: Bool)
    case accept(nextWord: Bool, backtick: Bool), escape
    case requestCompletion(repeating: Bool), checkParagraph(repeating: Bool)

    static func keyDown(_ code: UInt16, flags: NSEvent.ModifierFlags, repeating: Bool,
                        hasSuggestion: Bool) -> Self {
        if WritingShortcut.requestsCompletion(keyCode: code, modifiers: flags) {
            return .requestCompletion(repeating: repeating)
        }
        if WritingShortcut.checksParagraph(keyCode: code, modifiers: flags) {
            return .checkParagraph(repeating: repeating)
        }
        let plain = flags.intersection([.command, .control, .option, .shift]).isEmpty
        let shortcut = !flags.isDisjoint(with: [.command, .control])
        switch code {
        case 36, 76: return .dismiss // Return and keypad Enter always pass through.
        case 48:
            guard hasSuggestion, !shortcut else { return .dismiss }
            return .accept(nextWord: !flags.isDisjoint(with: [.option, .shift]), backtick: false)
        case 50 where plain && hasSuggestion: return .accept(nextWord: true, backtick: true)
        case 53: return plain && hasSuggestion ? .escape : .dismiss
        default: break
        }
        let arrow = (123...126).contains(code)
        if shortcut {
            guard arrow || [0, 6, 7, 9, 51].contains(code) else { return .dismiss }
            return .refresh(caretMoved: arrow || code == 0, dismiss: true)
        }
        return .refresh(caretMoved: arrow || [115, 116, 119, 121].contains(code), dismiss: false)
    }

    /// Called on the tap thread. Keep queued edits in order with a subsequent Tab.
    func deliver(_ handle: @escaping @MainActor @Sendable (Self) -> Bool) -> Bool {
        switch self {
        case .accept, .escape, .requestCompletion, .checkParagraph:
            return DispatchQueue.main.sync { handle(self) }
        case .pointerDown, .pointerUp, .dismiss, .refresh:
            DispatchQueue.main.async { _ = handle(self) }
            return false
        }
    }
}

/// The event tap must keep running while AppKit waits for the window server,
/// Accessibility or the spelling service. The port is set once before starting
/// the thread. The thread retains its callback context until its run loop exits.
final class KeyboardEventTap: @unchecked Sendable {
    private var port: CFMachPort!
    private let runLoop = OSAllocatedUnfairLock<CFRunLoop?>(uncheckedState: nil)
    private let hasSuggestion = OSAllocatedUnfairLock(initialState: false)
    private let handle: @MainActor @Sendable (KeyboardInput) -> Bool

    var isRunning: Bool { CGEvent.tapIsEnabled(tap: port) }

    init?(handle: @escaping @MainActor @Sendable (KeyboardInput) -> Bool) {
        self.handle = handle
        let mask = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue) | (1 << CGEventType.scrollWheel.rawValue)
        port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, context in
                guard let context else { return .passUnretained(event) }
                let tap = Unmanaged<KeyboardEventTap>.fromOpaque(context).takeUnretainedValue()
                return autoreleasepool {
                    tap.consume(type, event) ? nil : .passUnretained(event)
                }
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard port != nil else { return nil }
        let thread = Thread { [self] in
            let loop = CFRunLoopGetCurrent()!
            runLoop.withLockUnchecked { $0 = loop }
            guard CFMachPortIsValid(port) else { return }
            let source = CFMachPortCreateRunLoopSource(nil, port, 0)
            CFRunLoopAddSource(loop, source, .defaultMode)
            CFRunLoopRun()
            CFRunLoopRemoveSource(loop, source, .defaultMode)
        }
        thread.name = "FreeTypist keyboard"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func setHasSuggestion(_ value: Bool) {
        hasSuggestion.withLock { $0 = value }
    }

    func stop() {
        CFMachPortInvalidate(port)
        if let loop = runLoop.withLockUnchecked({ $0 }) { CFRunLoopStop(loop) }
    }

    private func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let input: KeyboardInput
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if CFMachPortIsValid(port) { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        case .leftMouseDown, .rightMouseDown, .scrollWheel: input = .pointerDown
        case .leftMouseUp: input = .pointerUp
        case .keyDown:
            guard event.getIntegerValueField(.eventSourceUserData) != AccessibilityService.syntheticEventMarker else {
                return false
            }
            input = .keyDown(UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
                             flags: NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)),
                             repeating: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                             hasSuggestion: hasSuggestion.withLock { $0 })
        default: return false
        }
        // Invalidate in-flight writes before forwarding input, even if AppKit is busy.
        if input != .pointerUp { AccessibilityService.shared.cancelPendingInsertion() }
        return input.deliver { [weak self] action in
            guard let self, CFMachPortIsValid(self.port) else { return false }
            return self.handle(action)
        }
    }
}
