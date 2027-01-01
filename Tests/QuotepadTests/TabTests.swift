import XCTest
@testable import Quotepad

final class TabTests: XCTestCase {
    func testArrowsStopAtTheFirstAndLastTab() {
        XCTAssertEqual(AppDelegate.tabPosition(from: 0, by: -1, count: 3, wraps: false), 0)
        XCTAssertEqual(AppDelegate.tabPosition(from: 2, by: 1, count: 3, wraps: false), 2)
        XCTAssertEqual(AppDelegate.tabPosition(from: 1, by: -1, count: 3, wraps: false), 0)
        XCTAssertEqual(AppDelegate.tabPosition(from: 1, by: 1, count: 3, wraps: false), 2)
    }

    func testOtherShortcutsWrapAround() {
        XCTAssertEqual(AppDelegate.tabPosition(from: 0, by: -1, count: 3, wraps: true), 2)
        XCTAssertEqual(AppDelegate.tabPosition(from: 2, by: 1, count: 3, wraps: true), 0)
        XCTAssertEqual(AppDelegate.tabPosition(from: 0, by: 1, count: 3, wraps: true), 1)
    }
}
