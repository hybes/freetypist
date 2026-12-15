import AppKit
import XCTest
@testable import FreeTypist

final class KeyboardInputTests: XCTestCase {
    @MainActor
    func testTypingDoesNotWaitForBusyMainThread() {
        // Hold the main thread until the tap has returned the entire burst.
        // A synchronous hop for even one event would time out here.
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInteractive).async {
            for _ in 0..<100 {
                for code: UInt16 in [0, 1, 49, 51, 36, 76, 123] {
                    let input = KeyboardInput.keyDown(code, flags: [], repeating: false, hasSuggestion: true)
                    XCTAssertFalse(input.deliver { _ in true })
                }
            }
            for code: UInt16 in [48, 50, 53] {
                let input = KeyboardInput.keyDown(code, flags: [], repeating: false, hasSuggestion: false)
                XCTAssertFalse(input.deliver { _ in true })
            }
            for input in [KeyboardInput.pointerDown, .pointerUp] {
                XCTAssertFalse(input.deliver { _ in true })
            }
            finished.signal()
        }
        XCTAssertEqual(finished.wait(timeout: .now() + 1), .success)
    }

    @MainActor
    func testShortcutDecisionFollowsEarlierInputAndCanPassThrough() async {
        var received: [KeyboardInput] = []
        let handle: @MainActor @Sendable (KeyboardInput) -> Bool = { input in
            received.append(input)
            return input == .escape
        }
        await Task.detached {
            let key = KeyboardInput.keyDown(14, flags: [], repeating: false, hasSuggestion: true)
            let tab = KeyboardInput.keyDown(48, flags: [], repeating: false, hasSuggestion: true)
            let escape = KeyboardInput.keyDown(53, flags: [], repeating: false, hasSuggestion: true)
            XCTAssertFalse(key.deliver(handle))
            XCTAssertFalse(tab.deliver(handle))
            XCTAssertTrue(escape.deliver(handle))
        }.value
        XCTAssertEqual(received, [.refresh(caretMoved: false, dismiss: false),
                                  .accept(nextWord: false, backtick: false), .escape])
    }

    func testOnlyWritingShortcutsCanInterceptInput() {
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeating: Bool = false) -> KeyboardInput {
            .keyDown(code, flags: flags, repeating: repeating, hasSuggestion: true)
        }
        XCTAssertEqual(key(48, .shift), .accept(nextWord: true, backtick: false))
        XCTAssertEqual(key(48, .option), .accept(nextWord: true, backtick: false))
        XCTAssertEqual(key(48, .command), .dismiss)
        XCTAssertEqual(key(50), .accept(nextWord: true, backtick: true))
        XCTAssertEqual(key(50, .shift), .refresh(caretMoved: false, dismiss: false))
        XCTAssertEqual(key(53, .option), .dismiss)
        XCTAssertEqual(key(36, .command), .dismiss)
        XCTAssertEqual(key(76), .dismiss)
        XCTAssertEqual(key(1, [.control, .option], repeating: true), .checkParagraph(repeating: true))
        XCTAssertEqual(key(49, [.control, .shift]), .requestCompletion(repeating: false))
        XCTAssertEqual(key(9, .command), .refresh(caretMoved: false, dismiss: true))
        XCTAssertEqual(key(123, .command), .refresh(caretMoved: true, dismiss: true))
    }

    @MainActor
    func testTypingWithNoFeedbackDoesNotRepublishAnEmptyOverlay() {
        let feedback = ReplacementFeedback()
        var messages: [String?] = []
        let observer = feedback.$message.dropFirst().sink { messages.append($0) }
        defer { observer.cancel() }
        feedback.clear()
        feedback.show("Done")
        feedback.clear()
        feedback.clear()
        XCTAssertEqual(messages, ["Done", nil])
    }
}
