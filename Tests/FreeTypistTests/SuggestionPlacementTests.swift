import AppKit
import XCTest
@testable import FreeTypist

final class SuggestionPlacementTests: XCTestCase {
    func testPlaceholderAndInvisibleEditorContentsAreNotDrafts() {
        let hint = "Type your own answer, or leave this blank to use the selected option."
        for value in ["", " \n\t", "\u{200B}\u{FEFF}", hint, hint + "\n"] {
            XCTAssertFalse(WritingInputPolicy.hasDraft(value, placeholder: hint))
        }
        for value in ["Type your own", "🧑🏽‍💻", "こんにちは", "Hello\n"] {
            XCTAssertTrue(WritingInputPolicy.hasDraft(value, placeholder: hint))
        }
    }

    func testSwitchingFieldsOrClearingTheSameEditorInvalidatesAnOffer() {
        let field = CGRect(x: 100, y: 200, width: 700, height: 54)
        let anchor = SuggestionAnchor(pid: 42, identity: 7, selection: NSRange(location: 13, length: 0),
                                      characterCount: 13, field: field)
        func matches(_ identifier: UInt = 7, _ caret: Int = 13, _ count: Int? = 13,
                     _ rect: CGRect? = nil) -> Bool {
            anchor.matches(identity: identifier, selection: NSRange(location: caret, length: 0),
                           characterCount: count, field: rect ?? field)
        }
        XCTAssertTrue(matches())
        XCTAssertTrue(matches(7, 13, nil)) // Not all editors expose AXNumberOfCharacters.
        XCTAssertFalse(matches(8))
        XCTAssertFalse(matches(7, 0, 0))
        XCTAssertFalse(matches(7, 13, 0))
        XCTAssertFalse(matches(7, 10))
        XCTAssertFalse(matches(7, 13, 13, field.offsetBy(dx: 0, dy: 50)))
    }

    func testReportedCaretMustBelongToTheField() {
        let field = CGRect(x: 20, y: 50, width: 400, height: 42)
        let caret = CGRect(x: 420, y: 55, width: 1, height: 19)
        XCTAssertEqual(AccessibilityService.caretAnchor(measured: caret, field: field), caret)
        XCTAssertNil(AccessibilityService.caretAnchor(measured: caret.offsetBy(dx: 10, dy: 0), field: field))
        XCTAssertNil(AccessibilityService.caretAnchor(measured: caret.offsetBy(dx: 0, dy: -40), field: field))
        XCTAssertEqual(AccessibilityService.caretAnchor(measured: nil, field: field), AccessibilityService.fieldAnchor(field))
    }

    func testQuestionDoesNotTriggerAnAnswerFromTheModel() {
        XCTAssertEqual(PromptBuilder.cleanCompletionText(" Because", precedingText: "Do you know why?"), "")
        XCTAssertEqual(PromptBuilder.cleanCompletionText("Because it failed.", precedingText: "Any idea? "), "")
        XCTAssertEqual(PromptBuilder.cleanCompletionText("If so, when?", precedingText: "Can you help? "), "If so, when?")
        XCTAssertEqual(PromptBuilder.cleanCompletionText("because it failed", precedingText: "We stopped "), "because it failed")
    }

    @MainActor
    func testProportionalT3AnswerDoesNotBorrowTheMonospacedBlockCursor() {
        let font = NSFont.systemFont(ofSize: 15)
        let style = InlineTextStyle(attributes: [.font: font], lineHeight: 20,
                                    bundleIdentifier: "com.t3tools.t3code", glyphWidth: 4)
        let caret = CGRect(x: 220, y: 300, width: 1, height: 20)
        XCTAssertFalse(style.blockCursor)
        XCTAssertEqual(style.clearingCursor(caret), caret)
        XCTAssertEqual(style.inlineText(" done"), " done")
        XCTAssertFalse(style.font(offset: 0).isFixedPitch)
    }

    @MainActor
    func testMidLineTextIsNotRepeatedAcrossPunctuation() {
        XCTAssertEqual(CompletionEngine.beforeExistingText(" the report tomorrow.", following: " tomorrow"), " the report")
        XCTAssertEqual(CompletionEngine.beforeExistingText(" the report tomorrow", following: " tomorrow."), " the report")
        XCTAssertEqual(CompletionEngine.beforeExistingText(" this by Friday", following: " by Friday."), " this")
        XCTAssertEqual(CompletionEngine.beforeExistingText(" use Swift", following: " SwiftUI"), " use Swift")
        XCTAssertEqual(CompletionEngine.beforeExistingText(" v1.2", following: " v1.3"), " v1.2")
        XCTAssertEqual(CompletionEngine.beforeExistingText(" start", following: " starting"), " start")
    }
}
