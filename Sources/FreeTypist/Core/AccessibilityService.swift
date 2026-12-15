import Cocoa
import ApplicationServices
import Foundation

/// A lightweight check for an editor changing underneath a pending or visible
/// suggestion. No draft text is needed to verify its position.
struct SuggestionAnchor: Equatable, Sendable {
    let pid: pid_t
    let identity: UInt
    let selection: NSRange
    let characterCount: Int
    let field: CGRect?

    func matches(identity: UInt, selection: NSRange, characterCount: Int?, field: CGRect?) -> Bool {
        self.identity == identity && self.selection == selection
            && (characterCount == nil || characterCount == self.characterCount)
            && self.field == field
    }
}

public struct CaretInfo: Sendable {
    let anchor: SuggestionAnchor
    public var elementHash: UInt { anchor.identity }
    public let screenRect: CGRect
    public let hasValidCaretRect: Bool
    public var estimatedFontSize: CGFloat { textStyle.pointSize }
    let textStyle: InlineTextStyle
    let fieldRect: CGRect?
    let anchorToField: Bool
    public let precedingText: String
    public let followingText: String
    public let selectedText: String
    public let appName: String
    public let bundleId: String?
    public let windowTitle: String?
    public let domain: String?
}

public final class AccessibilityService: @unchecked Sendable {
    public static let shared = AccessibilityService()

    private let lock = NSLock()
    private var enhancedPIDs = Set<pid_t>()

    private init() {}

    public static func isAccessibilityGranted() -> Bool {
        // A successful query for public AX metadata (such as the frontmost app)
        // does not establish authorisation to read or edit another app's text.
        return AXIsProcessTrustedWithOptions(nil)
    }

    public static func requestAccessibilityPermission() {
        // The SDK exposes this key as a mutable C global, which is unavailable under Swift 6 concurrency.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    public static func openSystemSettingsAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Enables AXManualAccessibility and AXEnhancedUserInterface on Chromium/Electron/WebKit apps
    /// (Antigravity, Cursor, VS Code, Slack, Discord, Chrome, Notion, Obsidian) so they expose exact inline text metrics.
    private func enableEnhancedAccessibilityIfNeeded(for pid: pid_t) {
        lock.lock()
        let alreadyEnabled = enhancedPIDs.contains(pid)
        if !alreadyEnabled {
            enhancedPIDs.insert(pid)
        }
        lock.unlock()

        if !alreadyEnabled {
            let appAX = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appAX, 0.04)
            _ = AXUIElementSetAttributeValue(appAX, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            _ = AXUIElementSetAttributeValue(appAX, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    public func getCurrentCaretInfo() -> CaretInfo? {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return nil }
        let elementPID = frontApp.processIdentifier
        let appName = frontApp.localizedName ?? "App"
        let bundleId = frontApp.bundleIdentifier
        enableEnhancedAccessibilityIfNeeded(for: elementPID)
        guard let axElement = Self.focusedElement(pid: elementPID, timeout: 0.04) else { return nil }

        // Check secure and navigation controls before requesting any text.
        let control = Self.writingControl(axElement)
        guard control.allowed else { return nil }

        // Read window title if available
        var windowTitle: String?
        let appAX = AXUIElementCreateApplication(elementPID)
        AXUIElementSetMessagingTimeout(appAX, 0.04)
        var focusedWin: AnyObject?
        if AXUIElementCopyAttributeValue(appAX, kAXFocusedWindowAttribute as CFString, &focusedWin) == .success,
           let win = focusedWin, CFGetTypeID(win) == AXUIElementGetTypeID() {
            let window = win as! AXUIElement
            AXUIElementSetMessagingTimeout(window, 0.04)
            var titleObj: AnyObject?
            if AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleObj) == .success {
                windowTitle = titleObj as? String
            }
        }

        guard !SecretSanitizer.isPrivateWindow(windowTitle) else { return nil }
        let domain = Self.inferDomain(fromWindowTitle: windowTitle, bundleId: bundleId)

        let values = Self.attributes(of: axElement, [kAXValueAttribute, kAXSelectedTextRangeAttribute,
                                                   kAXPositionAttribute, kAXSizeAttribute])
        let valueObj = values[0]
        guard let fullText = (valueObj as? String) ?? (valueObj as? NSAttributedString)?.string,
              WritingInputPolicy.hasDraft(fullText, placeholder: control.placeholder),
              let selectedRange = Self.selection(values[1]),
              TextEditingContext.isValidRange(selectedRange, in: fullText) else { return nil }
        let nsText = fullText as NSString
        let loc = selectedRange.location
        let selLen = selectedRange.length
        let precedingText = nsText.substring(to: loc)
        let selectedText = selLen > 0 ? nsText.substring(with: NSRange(location: loc, length: selLen)) : ""
        let followingText = nsText.substring(from: loc + selLen)

        let field = Self.fieldBounds(values[2], values[3])
        var glyphWidth: CGFloat?
        let measured = resolveCaretAXRect(axElement: axElement, nsText: nsText, loc: loc,
                                          glyphWidth: &glyphWidth)
        // A small field is a safe anchor for a separate popover. An estimated
        // column in a scrolled or wrapped document is not a reliable caret.
        let anchor = Self.caretAnchor(measured: measured, field: field)
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let convertedRect = anchor.map { Self.cocoaCaretRect(from: $0, primaryScreenTop: primaryTop) } ?? .zero
        let isVisible = anchor != nil && NSScreen.screens.contains { $0.frame.intersects(convertedRect) }
        let attributes = isVisible && measured != nil
            ? typingAttributes(axElement, text: nsText, location: loc, attributedValue: valueObj as? NSAttributedString)
            : [:]
        let style = InlineTextStyle(attributes: attributes, lineHeight: measured?.height ?? 18,
                                    bundleIdentifier: bundleId, glyphWidth: glyphWidth)

        return CaretInfo(
            anchor: SuggestionAnchor(pid: elementPID, identity: CFHash(axElement), selection: selectedRange,
                                     characterCount: nsText.length, field: field),
            screenRect: convertedRect,
            hasValidCaretRect: isVisible,
            textStyle: style,
            fieldRect: field.map { Self.cocoaCaretRect(from: $0, primaryScreenTop: primaryTop) },
            anchorToField: measured == nil,
            precedingText: precedingText,
            followingText: followingText,
            selectedText: selectedText,
            appName: appName,
            bundleId: bundleId,
            windowTitle: windowTitle,
            domain: domain
        )
    }

    private func resolveCaretAXRect(
        axElement: AXUIElement,
        nsText: NSString,
        loc: Int,
        glyphWidth: inout CGFloat?
    ) -> CGRect? {
        if let rect = Self.caretBounds(in: nsText, location: loc, boundsForRange: { range in
            let rect = queryBoundsForRange(axElement: axElement, location: range.location, length: range.length)
            if range.length == 1 { glyphWidth = rect?.width }
            return rect
        }) {
            return rect
        }

        // Strategy C: WebKit / Chromium / Electron AXSelectedTextMarkerRange -> AXBoundsForTextMarkerRange
        var markerRangeObj: AnyObject?
        if AXUIElementCopyAttributeValue(axElement, "AXSelectedTextMarkerRange" as CFString, &markerRangeObj) == .success,
           let markerRange = markerRangeObj {
            var markerBoundsObj: AnyObject?
            if AXUIElementCopyParameterizedAttributeValue(
                axElement,
                "AXBoundsForTextMarkerRange" as CFString,
                markerRange,
                &markerBoundsObj
            ) == .success,
               let bObj = markerBoundsObj,
               CFGetTypeID(bObj) == AXValueGetTypeID() {
                var rect = CGRect.zero
                AXValueGetValue(bObj as! AXValue, .cgRect, &rect)
                if Self.isPlausibleAXRect(rect) {
                    return CGRect(x: rect.maxX, y: rect.minY, width: 1, height: rect.height)
                }
            }
        }

        return nil
    }

    private func typingAttributes(_ element: AXUIElement, text: NSString, location: Int,
                                  attributedValue: NSAttributedString?) -> [NSAttributedString.Key: Any] {
        guard text.length > 0 else { return [:] }
        let glyph = text.rangeOfComposedCharacterSequence(at: max(0, location - 1))
        if let attributedValue, attributedValue.length == text.length {
            return attributedValue.attributes(at: glyph.location, effectiveRange: nil)
        }
        var range = CFRange(location: glyph.location, length: glyph.length)
        var value: CFTypeRef?
        guard let parameter = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(element, kAXAttributedStringForRangeParameterizedAttribute as CFString,
                                                          parameter, &value) == .success,
              let attributed = value as? NSAttributedString, attributed.length > 0 else { return [:] }
        return attributed.attributes(at: 0, effectiveRange: nil)
    }

    private static func attributes(of element: AXUIElement, _ keys: [String]) -> [AnyObject?] {
        var values: CFArray?
        if AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &values) == .success,
           let result = values as? [AnyObject], result.count == keys.count {
            return result
        }
        // Some controls only implement individual attribute queries.
        return keys.map { key in
            var value: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(element, key as CFString, &value)
            return value
        }
    }

    private static func selection(_ value: AnyObject?) -> NSRange? {
        var range = CFRange()
        guard let value, CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    /// Recheck the focused field without fetching its text, font or window
    /// title. The host can replace its composer without a mouse or key event.
    static func isCurrent(_ anchor: SuggestionAnchor) -> Bool {
        guard let element = focusedElement(pid: anchor.pid, timeout: 0.04),
              CFHash(element) == anchor.identity else { return false }
        let values = attributes(of: element, [kAXSelectedTextRangeAttribute, kAXNumberOfCharactersAttribute,
                                             kAXPositionAttribute, kAXSizeAttribute, kAXSubroleAttribute])
        guard let range = selection(values[0]), values[4] as? String != "AXSecureTextField" else { return false }
        return anchor.matches(identity: CFHash(element), selection: range,
                              characterCount: (values[1] as? NSNumber)?.intValue,
                              field: fieldBounds(values[2], values[3]))
    }

    private static func fieldBounds(_ origin: AnyObject?, _ dimensions: AnyObject?) -> CGRect? {
        var position = CGPoint.zero
        var size = CGSize.zero
        guard let origin, let dimensions, CFGetTypeID(origin) == AXValueGetTypeID(),
              CFGetTypeID(dimensions) == AXValueGetTypeID(),
              AXValueGetValue(origin as! AXValue, .cgPoint, &position),
              AXValueGetValue(dimensions as! AXValue, .cgSize, &size),
              position.x.isFinite, position.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 24, size.height > 12 else { return nil }
        return CGRect(origin: position, size: size)
    }

    static func caretAnchor(measured: CGRect?, field: CGRect?) -> CGRect? {
        guard let field else { return measured }
        guard let measured else { return fieldAnchor(field) }
        // Discard stale coordinates after a reflow or scroll. A caret can
        // sit just on the border of a field.
        return field.insetBy(dx: -2, dy: -2).contains(CGPoint(x: measured.minX, y: measured.midY)) ? measured : nil
    }

    static func fieldAnchor(_ field: CGRect) -> CGRect? {
        guard field.height <= 64 else { return nil }
        return CGRect(x: field.minX + 6, y: field.minY, width: 1, height: field.height)
    }

    /// NSTextView can report a zero-length AX range one line above its real
    /// insertion point. Character ranges have the correct vertical bounds.
    /// Retain the insertion point's x (including bidirectional text), but anchor
    /// its line to a neighbouring glyph. Prefer the next glyph at soft wraps.
    static func caretBounds(in text: NSString, location: Int,
                            boundsForRange: (NSRange) -> CGRect?) -> CGRect? {
        guard location >= 0, location <= text.length else { return nil }
        let zero = boundsForRange(NSRange(location: location, length: 0))
            .flatMap { isPlausibleAXRect($0) ? $0 : nil }

        func aligned(to range: NSRange, trailing: Bool) -> CGRect? {
            guard !text.substring(with: range).contains(where: \.isNewline),
                  let glyph = boundsForRange(range), isPlausibleAXRect(glyph) else { return nil }
            if let zero {
                // A previous character can belong to the preceding wrapped line.
                // Do not move a valid insertion point back to that line.
                guard zero.minX >= glyph.minX - 2, zero.minX <= glyph.maxX + 2 else { return nil }
            }
            return CGRect(x: zero?.minX ?? (trailing ? glyph.maxX : glyph.minX),
                          y: glyph.minY, width: zero?.width ?? 0, height: glyph.height)
        }
        if location < text.length,
           let next = aligned(to: text.rangeOfComposedCharacterSequence(at: location), trailing: false) {
            return next
        }
        if location > 0,
           let previous = aligned(to: text.rangeOfComposedCharacterSequence(at: location - 1), trailing: true) {
            return previous
        }
        return zero
    }

    static func cocoaCaretRect(from axRect: CGRect, primaryScreenTop: CGFloat) -> CGRect {
        // Flip the actual rectangle before estimating a font size. Clamping the
        // height here moves the caret, especially in large text and other displays.
        CGRect(x: axRect.minX, y: primaryScreenTop - axRect.maxY,
               width: max(axRect.width, 1), height: axRect.height)
    }

    private func queryBoundsForRange(axElement: AXUIElement, location: Int, length: Int) -> CGRect? {
        var range = CFRange(location: location, length: length)
        guard let axRangeVal = AXValueCreate(.cfRange, &range) else { return nil }
        var boundsObj: AnyObject?
        let status = AXUIElementCopyParameterizedAttributeValue(
            axElement,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            axRangeVal,
            &boundsObj
        )
        guard status == .success, let bObj = boundsObj, CFGetTypeID(bObj) == AXValueGetTypeID() else {
            return nil
        }
        var rect = CGRect.zero
        AXValueGetValue(bObj as! AXValue, .cgRect, &rect)
        return rect
    }

    static func isPlausibleAXRect(_ rect: CGRect) -> Bool {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite else {
            return false
        }
        // Reject (0,0) origin or zero-height rects
        guard rect.width >= 0 && rect.height >= 8 && rect.height <= 120 else {
            return false
        }
        return true
    }

    private static func inferDomain(fromWindowTitle title: String?, bundleId: String?) -> String? {
        guard let title = title?.lowercased() else { return nil }
        let knownDomains = [
            "github.com", "gmail.com", "mail.google.com", "docs.google.com",
            "slack.com", "notion.so", "linear.app", "discord.com", "linkedin.com", "x.com"
        ]
        for dom in knownDomains where title.contains(dom.replacingOccurrences(of: ".com", with: "")) {
            return dom
        }
        return nil
    }

    public static let syntheticEventMarker: Int64 = 0x46545950
    private var inserting = false
    public private(set) var isPerformingSyntheticInsertion: Bool {
        get { lock.lock(); defer { lock.unlock() }; return inserting }
        set { lock.lock(); inserting = newValue; lock.unlock() }
    }
    private var insertionGeneration = 0

    func cancelPendingInsertion() { lock.withLock { insertionGeneration &+= 1 } }

    @MainActor
    func captureTextTarget() -> (AccessibilityTextTarget, TextInputSnapshot)? {
        let generation = lock.withLock { insertionGeneration }
        guard let (pid, element) = Self.focusedTextElement() else { return nil }
        let control = Self.writingControl(element)
        guard control.allowed else { return nil }
        let target = AccessibilityTextTarget(pid: pid, element: element) { [weak self] in
            guard let self else { return false }
            return lock.withLock { insertionGeneration == generation }
        }
        guard let snapshot = target.snapshot(), snapshot.isValid,
              WritingInputPolicy.hasDraft(snapshot.text, placeholder: control.placeholder) else { return nil }
        return (target, snapshot)
    }

    @MainActor
    func apply(_ edit: TextReplacement, to target: AccessibilityTextTarget) async -> TextReplacementResult {
        guard !isPerformingSyntheticInsertion else { return .interrupted }
        isPerformingSyntheticInsertion = true
        defer { isPerformingSyntheticInsertion = false }
        return await TextReplacementWriter.apply(edit, to: target)
    }

    @MainActor
    func apply(_ correction: SentenceSpellingCorrection, to target: AccessibilityTextTarget) async -> TextReplacementResult {
        guard !isPerformingSyntheticInsertion else { return .interrupted }
        isPerformingSyntheticInsertion = true
        defer { isPerformingSyntheticInsertion = false }
        return await TextReplacementWriter.apply(correction, to: target)
    }

    @MainActor
    fileprivate static func focusedTextElement() -> (pid_t, AXUIElement)? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let element = focusedElement(pid: pid, timeout: 0.15) else { return nil }
        return (pid, element)
    }

    private static func focusedElement(pid: pid_t, timeout: Float) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) != .success {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, timeout)
            _ = AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value)
        }
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return nil }
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    private static func writingControl(_ element: AXUIElement) -> (allowed: Bool, placeholder: String?) {
        let metadata = attributes(of: element, [kAXRoleAttribute, kAXSubroleAttribute,
            kAXPlaceholderValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute])
        let allowed = WritingInputPolicy.allowsSuggestions(role: metadata[0] as? String ?? "",
            subrole: metadata[1] as? String, labels: metadata.dropFirst(2).compactMap { $0 as? String })
        return (allowed, metadata[2] as? String)
    }
}

@MainActor
final class AccessibilityTextTarget: TextReplacementTarget {
    private let pid: pid_t
    private let element: AXUIElement
    private let isValid: () -> Bool
    var supportsDirectReplacement: Bool? {
        guard isValid() else { return nil }
        // Chromium advertises AXSelectedText but its web renderer does not
        // implement kReplaceSelectedText. Do not issue a no-op and then wait.
        // https://github.com/chromium/chromium/blob/main/content/renderer/accessibility/render_accessibility_impl.cc
        var chromiumNode: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "ChromeAXNodeId" as CFString, &chromiumNode) == .success,
           chromiumNode != nil { return false }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success else { return nil }
        return settable.boolValue
    }

    init(pid: pid_t, element: AXUIElement, isValid: @escaping () -> Bool) {
        self.pid = pid
        self.element = element
        self.isValid = isValid
    }

    func snapshot() -> TextInputSnapshot? {
        guard isValid(), let (focusedPID, focused) = AccessibilityService.focusedTextElement(),
              focusedPID == pid, CFEqual(focused, element) else { return nil }
        var role: CFTypeRef?
        var subrole: CFTypeRef?
        _ = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        _ = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        guard subrole as? String != "AXSecureTextField",
              ["AXTextField", "AXTextArea", "AXComboBox"].contains(role as? String ?? "") else { return nil }
        var value: CFTypeRef?
        var selection: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
              let text = (value as? String) ?? (value as? NSAttributedString)?.string,
              AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selection) == .success,
              let selection, CFGetTypeID(selection) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(selection as! AXValue, .cfRange, &range) else { return nil }
        let snapshot = TextInputSnapshot(identity: CFHash(element), text: text,
                                         selection: NSRange(location: range.location, length: range.length))
        // Text and selection can arrive in separate AX updates. Preserve that
        // intermediate snapshot for the writer to recognise and wait for.
        // Starting an edit still requires a fully valid snapshot.
        return snapshot
    }

    func select(_ range: NSRange) -> Bool {
        guard let current = snapshot(), TextEditingContext.isValidRange(range, in: current.text) else { return false }
        var cfRange = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &cfRange) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    func replaceSelectedText(_ text: String) -> Bool {
        guard snapshot()?.isValid == true else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success
    }

    func typeText(_ text: String) -> Bool {
        guard snapshot()?.isValid == true, text.utf16.count <= 20 else { return false }
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { return false }
        let units = Array(text.utf16)
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData, value: AccessibilityService.syntheticEventMarker)
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event.postToPid(pid)
        }
        return true
    }
}
