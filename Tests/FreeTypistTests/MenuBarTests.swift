import AppKit
import XCTest
@testable import FreeTypist

final class MenuBarTests: XCTestCase {
    @MainActor
    func testStatusItemCanBeHiddenRemovedAndRestoredWithoutQuitting() {
        _ = NSApplication.shared
        let name = "FreeTypistTests.\(UUID().uuidString)"
        let bar = NSStatusBar.system
        let controller = MenuBarController()
        let item = bar.statusItem(withLength: NSStatusItem.variableLength)
        controller.attachStatusItem(item, name: name)
        defer { item.isVisible = true; bar.removeStatusItem(item) }
        XCTAssertEqual(item.behavior, [.removalAllowed])
        XCTAssertTrue(controller.isVisibleInMenuBar)
        controller.setVisibleInMenuBar(false)
        XCTAssertFalse(item.isVisible)
        XCTAssertFalse(controller.isVisibleInMenuBar)
        controller.setVisibleInMenuBar(true)
        XCTAssertTrue(item.isVisible)
        // The system can change visibility directly when the user Command-drags the item.
        item.isVisible = false
        XCTAssertFalse(controller.isVisibleInMenuBar)
        let restored = bar.statusItem(withLength: NSStatusItem.variableLength)
        let relaunched = MenuBarController()
        relaunched.attachStatusItem(restored, name: name)
        defer { bar.removeStatusItem(restored) }
        XCTAssertFalse(restored.isVisible)
        XCTAssertFalse(relaunched.isVisibleInMenuBar)
        relaunched.setVisibleInMenuBar(true)
        XCTAssertTrue(restored.isVisible)
        controller.setVisibleInMenuBar(true)
        XCTAssertTrue(controller.isVisibleInMenuBar)
    }
}
