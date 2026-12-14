import Cocoa
import SwiftUI
import Combine
import CoreGraphics

@MainActor
public final class GhostOverlayPanel: NSPanel {
    public static let shared = GhostOverlayPanel()

    private var cancellables = Set<AnyCancellable>()
    private var lastCaretRect: CGRect = .zero
    private var hasValidCaretPosition: Bool = false
    private var caretApplicationPID: pid_t?
    private var style = InlineTextStyle(pointSize: 13.5)
    private let textMetrics = NSLayoutManager()
    private var fieldRect: CGRect?
    private var anchorToField = false
    public var detectedFontSize: CGFloat { style.pointSize }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    private init() {
        super.init(
            contentRect: NSRect(x: -2000, y: -2000, width: 240, height: 24),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.assistiveTechHighWindow)))
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let hostingView = NSHostingView(rootView: GhostTextView())
        hostingView.sizingOptions = [.intrinsicContentSize]
        contentView = hostingView

        setupObservers()
    }

    private func setupObservers() {
        CompletionEngine.shared.$currentSuggestion
            .combineLatest(ReplacementFeedback.shared.$message)
            .receive(on: RunLoop.main)
            .sink { [weak self] suggestion, message in
                guard let self = self else { return }
                if message != nil || suggestion?.remainingText.isEmpty == false {
                    self.showOverlay()
                } else {
                    self.hideOverlay()
                }
            }
            .store(in: &cancellables)
    }

    public func invalidateCaretPosition() {
        hasValidCaretPosition = false
        caretApplicationPID = nil
        lastCaretRect = .zero
        hideOverlay()
    }

    public func updatePosition(caretScreenRect: CGRect, fontSize: CGFloat = 13.5) {
        updatePosition(caretScreenRect: caretScreenRect, style: InlineTextStyle(pointSize: fontSize))
    }

    func updatePosition(_ caret: CaretInfo) {
        updatePosition(caretScreenRect: caret.screenRect, style: caret.textStyle,
                       field: caret.fieldRect, anchorToField: caret.anchorToField)
    }

    func updatePosition(caretScreenRect: CGRect, style: InlineTextStyle,
                        field: CGRect? = nil, anchorToField: Bool = false) {
        guard caretScreenRect != .zero,
              style.pointSize.isFinite, style.pointSize > 0,
              caretScreenRect.origin.x.isFinite,
              caretScreenRect.origin.y.isFinite,
              caretScreenRect.width.isFinite, caretScreenRect.width >= 0,
              caretScreenRect.height.isFinite, caretScreenRect.height > 0 else {
            invalidateCaretPosition()
            return
        }

        lastCaretRect = style.clearingCursor(caretScreenRect)
        self.style = style
        self.fieldRect = field
        self.anchorToField = anchorToField
        hasValidCaretPosition = true
        caretApplicationPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if !layoutAtCaret() { hideOverlay() }
    }

    private func layoutAtCaret() -> Bool {
        guard hasValidCaretPosition, let host = contentView as? NSHostingView<GhostTextView> else { return false }
        let engine = CompletionEngine.shared
        let screen = NSScreen.screens.first { $0.frame.intersects(lastCaretRect) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
        var belowCaret = anchorToField || ReplacementFeedback.shared.message != nil
            || engine.activeAutocorrect?.replacementRange != nil
            || engine.paragraphSpellingSuggestion != nil || engine.hasTextAfterCaret
        let settings = AppSettings.shared
        let plainText = !settings.showShortcutBadges && engine.activeAutocorrect == nil
            && engine.activeEmojiCandidates.isEmpty

        // Fit the whole completion before showing it. Never shift text back
        // over the draft to make room, or accept words hidden beyond the field.
        let screenEdge = (screen?.visibleFrame.maxX ?? .infinity) - 8
        let available = min(fieldRect.map { $0.maxX - 4 } ?? .infinity, screenEdge) - lastCaretRect.maxX
        if !belowCaret, plainText, let text = engine.currentSuggestion?.remainingText,
           fieldRect != nil || available >= 16 {
            let font = style.font(offset: settings.ghostFontSizeOffset)
            let width = (style.inlineText(text) as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
            belowCaret = width > min(available, 680) || text.contains(where: \.isNewline)
        }
        if host.rootView.style != style || host.rootView.detached != belowCaret {
            host.rootView = GhostTextView(style: style, detached: belowCaret)
        }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        guard size.width > 1, size.height > 1 else { return false }
        if !plainText, size.width + 2 > available { belowCaret = true }

        if var frame = Self.placement(caret: lastCaretRect, contentSize: size,
                                      visibleFrame: screen?.visibleFrame, pureInline: plainText && !belowCaret,
                                      belowCaret: belowCaret) {
            // Native editors include the font's line spacing in the caret.
            // SwiftUI Text may omit it, especially at large point sizes.
            if plainText && !belowCaret, style.fontName != nil, !style.blockCursor {
                let font = style.font(offset: 0)
                let height = textMetrics.defaultLineHeight(for: font)
                if abs(height - lastCaretRect.height) < 1.5 {
                    let baseline = lastCaretRect.midY + height / 2 - textMetrics.defaultBaselineOffset(for: font)
                    frame.origin.y = (baseline + host.firstBaselineOffsetFromTop - (size.height + frame.height) / 2).rounded()
                }
            }
            // Size and origin move together. A later content resize must not
            // preserve an old top edge and shift streamed text off its baseline.
            setFrame(frame, display: false)
            return true
        }
        // Tab must never accept an invisible completion when the caret is too
        // close to the display edge to show even the start of its text.
        engine.dismiss()
        return false
    }

    static func placement(caret: CGRect, contentSize: CGSize, visibleFrame: CGRect?,
                          pureInline: Bool, belowCaret: Bool) -> CGRect? {
        var size = CGSize(width: min(max(contentSize.width, 16), 680),
                          height: max(contentSize.height, 18))
        var origin = CGPoint(x: caret.maxX + (pureInline ? 0 : 2),
                             y: belowCaret ? caret.minY - size.height - 6 : caret.midY - size.height / 2)
        if let visibleFrame {
            let usable = visibleFrame.insetBy(dx: 8, dy: 8)
            if pureInline {
                // Clip long suggestions at the display edge, rather than
                // shifting them backwards over the text already written.
                guard origin.x >= usable.minX, usable.maxX - origin.x >= 16 else { return nil }
                size.width = min(size.width, usable.maxX - origin.x)
            } else {
                size.width = min(size.width, usable.width)
                origin.x = min(max(origin.x, usable.minX), usable.maxX - size.width)
            }
            if belowCaret && origin.y < usable.minY { origin.y = caret.maxY + 6 }
            origin.y = min(max(origin.y, usable.minY), usable.maxY - size.height)
        }
        return CGRect(origin: origin, size: size)
    }

    public func showOverlay() {
        guard AppSettings.shared.isEnabled else {
            hideOverlay()
            return
        }
        // The playground draws ghost text inline inside its own NSTextView.
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if frontPID == ProcessInfo.processInfo.processIdentifier || frontPID != caretApplicationPID {
            hideOverlay()
            return
        }

        guard hasValidCaretPosition else {
            hideOverlay()
            return
        }

        // KeyboardHook supplies the caret for this request and invalidates it
        // on clicks, scrolling and app switches. Drawing each streamed word
        // needs no second read of the focused app's text and window metadata.
        guard layoutAtCaret() else { hideOverlay(); return }
        orderFrontRegardless()
    }

    public func hideOverlay() {
        if isVisible {
            orderOut(nil)
        }
    }

}
