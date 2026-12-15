import AppKit

/// Only the typing attributes of the adjacent character travel to the overlay.
/// Resolve the font on the main actor, without retaining the editor's string.
struct InlineTextStyle: Sendable, Equatable {
    let pointSize: CGFloat
    let fontName: String?
    let useMonospacedFallback: Bool
    let foreground: NSColor?
    let blockCursor: Bool

    init(pointSize: CGFloat) {
        self.pointSize = pointSize
        fontName = nil
        useMonospacedFallback = false
        foreground = nil
        blockCursor = false
    }

    init(attributes: [NSAttributedString.Key: Any], lineHeight: CGFloat,
         bundleIdentifier: String?, glyphWidth: CGFloat? = nil) {
        let native = attributes[.font] as? NSFont
        let ax = attributes[NSAttributedString.Key("AXFont")] as? [String: Any]
        let name = native?.fontName ?? ax?["AXFontName"] as? String
        let family = native?.familyName ?? ax?["AXFontFamily"] as? String
        let size = native?.pointSize ?? (ax?["AXFontSize"] as? NSNumber).map { CGFloat($0.doubleValue) }
        // A colour emoji or symbol can have a different font from the text around it.
        let symbol = name?.contains("Emoji") == true || name == "AppleSymbols"
        fontName = symbol ? nil : name ?? family
        let t3 = bundleIdentifier == "com.t3tools.t3code"
        let description = [name, family].compactMap { $0 }.joined(separator: " ").lowercased()
        let mono = native?.isFixedPitch == true || ["mono", "menlo", "courier", "consolas", "fixed", "code"]
            .contains(where: { description.contains($0) })
        // T3's question fields use a proportional font and a thin insertion
        // point. Only reserve a whole cell for its monospaced composer.
        let cell = glyphWidth.map { $0 >= lineHeight * 0.35 && $0 <= lineHeight * 0.65 } ?? false
        blockCursor = t3 && (mono || (fontName == nil && cell))
        useMonospacedFallback = mono || blockCursor
        if let size, size.isFinite, (7...96).contains(size), !symbol,
           size <= lineHeight * 1.2, size >= lineHeight * 0.4 {
            pointSize = size
        } else if blockCursor, let width = glyphWidth, cell {
            // The custom composer exposes a character cell even when its web
            // font isn't installed as a macOS font.
            pointSize = (width / 0.60).rounded()
        } else {
            pointSize = min(max(round(lineHeight * 0.76), 10), 72)
        }
        if let color = attributes[.foregroundColor] as? NSColor {
            foreground = color
        } else if let color = attributes[NSAttributedString.Key("AXForegroundColor")] as AnyObject?,
                  CFGetTypeID(color) == CGColor.typeID {
            foreground = NSColor(cgColor: color as! CGColor)
        } else {
            foreground = nil
        }
    }

    @MainActor
    func font(offset: Double) -> NSFont {
        let size = min(max(pointSize + CGFloat(offset), 7), 96)
        if let fontName, !fontName.hasPrefix("."), let font = NSFont(name: fontName, size: size),
           !blockCursor || font.isFixedPitch || font.fontDescriptor.symbolicTraits.contains(.monoSpace) {
            return font
        }
        if useMonospacedFallback { return .monospacedSystemFont(ofSize: size, weight: .medium) }
        return .systemFont(ofSize: size)
    }

    @MainActor
    func clearingCursor(_ caret: CGRect) -> CGRect {
        guard blockCursor else { return caret }
        var rect = caret
        rect.size.width = max(caret.width, (" " as NSString).size(withAttributes: [.font: font(offset: 0)]).width)
        return rect
    }

    func inlineText(_ text: String) -> String {
        // The block already occupies the leading space. Tab still inserts it.
        blockCursor && text.first == " " ? String(text.dropFirst()) : text
    }
}
