// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
@testable import OmniWM
import XCTest

@MainActor
final class MenuExtractorFlattenTests: XCTestCase {
    // A fake menu tree and a fake clock. Every AX read advances the clock by `readCost`.
    @MainActor
    private final class Tree {
        var children: [(AXUIElement, [AXUIElement])] = []
        var items: [(AXUIElement, [String: Any])] = []
        var now: TimeInterval = 0
        var readCost: TimeInterval = 0
        var timeouts: [Float] = []
        var readCount = 0

        func environment() -> MenuExtractorEnvironment {
            MenuExtractorEnvironment(
                now: { self.now },
                readAttribute: { element, attribute, timeout in
                    self.record(timeout)
                    if attribute == kAXRoleAttribute as CFString { return kAXMenuRole as String }
                    guard let value = self.children.first(where: { CFEqual($0.0, element) })?.1 else {
                        throw MenuExtractionError.ax(.cannotComplete)
                    }
                    return value
                },
                readAttributes: { element, names, timeout in
                    self.record(timeout)
                    guard let values = self.items.first(where: { CFEqual($0.0, element) })?.1 else {
                        throw MenuExtractionError.ax(.cannotComplete)
                    }
                    let keys = names as? [String] ?? []
                    return keys.map { values[$0] ?? (kCFNull as Any) }
                }
            )
        }

        private func record(_ timeout: Float) {
            readCount += 1
            timeouts.append(timeout)
            now += readCost
        }
    }

    func testGetMenuBarReadsUnderTheSubmenuTimeout() {
        let menuBar = AXUIElementCreateApplication(91_801)
        var seenTimeout: Float?
        let extractor = MenuExtractor(environment: MenuExtractorEnvironment(
            now: { 0 },
            readAttribute: { _, attribute, timeout in
                XCTAssertTrue(attribute == kAXMenuBarAttribute as CFString)
                seenTimeout = timeout
                return menuBar
            },
            readAttributes: { _, _, _ in [] }
        ))

        let result = extractor.getMenuBar(for: 91_800)

        XCTAssertEqual(seenTimeout, 0.25)
        XCTAssertTrue(result.map { CFEqual($0, menuBar) } == true)
    }

    func testGetMenuBarReturnsNilWhenTheReadFails() {
        let extractor = MenuExtractor(environment: MenuExtractorEnvironment(
            now: { 0 },
            readAttribute: { _, _, _ in throw MenuExtractionError.ax(.cannotComplete) },
            readAttributes: { _, _, _ in [] }
        ))

        XCTAssertNil(extractor.getMenuBar(for: 91_802))
    }

    func testFlattenWalksNestedMenusAndSkipsTheAppleMenu() {
        let tree = Tree()
        let bar = AXUIElementCreateApplication(91_810)
        let file = AXUIElementCreateApplication(91_811)
        let fileMenu = AXUIElementCreateApplication(91_812)
        let open = AXUIElementCreateApplication(91_813)
        let apple = AXUIElementCreateApplication(91_814)
        let appleMenu = AXUIElementCreateApplication(91_815)
        let about = AXUIElementCreateApplication(91_816)
        tree.children = [(bar, [apple, file]), (fileMenu, [open]), (appleMenu, [about])]
        tree.items = [
            (file, ["AXTitle": "File", "AXRole": "AXMenuBarItem", "AXEnabled": true, "AXChildren": [fileMenu]]),
            (open, ["AXTitle": "Open", "AXRole": "AXMenuItem", "AXEnabled": true]),
            (apple, ["AXTitle": "Apple", "AXRole": "AXMenuBarItem", "AXEnabled": true, "AXChildren": [appleMenu]]),
            (about, ["AXTitle": "About", "AXRole": "AXMenuItem", "AXEnabled": true])
        ]
        let extractor = MenuExtractor(environment: tree.environment())

        let items = extractor.flattenMenuItems(from: bar, excludeAppleMenu: true)

        XCTAssertEqual(items.map(\.fullPath), ["File > Open"])
    }

    func testDeadlineStopsFlatteningAndKeepsTheItemsReadSoFar() {
        let tree = Tree()
        tree.readCost = 0.3
        let bar = AXUIElementCreateApplication(91_820)
        let leaves = (0 ..< 40).map { AXUIElementCreateApplication(91_830 + pid_t($0)) }
        tree.children = [(bar, leaves)]
        tree.items = leaves.enumerated().map { index, element in
            (element, ["AXTitle": "Item \(index)", "AXRole": "AXMenuItem", "AXEnabled": true])
        }
        let extractor = MenuExtractor(environment: tree.environment(), flattenTimeout: 1.0)

        let items = extractor.flattenMenuItems(from: bar)

        XCTAssertFalse(items.isEmpty)
        XCTAssertLessThan(items.count, leaves.count)
        XCTAssertLessThanOrEqual(tree.readCount, 5)
    }

    func testEveryReadIsBoundedByTheSubmenuTimeoutAndTheRemainingDeadline() {
        let tree = Tree()
        tree.readCost = 0.1
        let bar = AXUIElementCreateApplication(91_870)
        let leaf = AXUIElementCreateApplication(91_871)
        tree.children = [(bar, [leaf])]
        tree.items = [(leaf, ["AXTitle": "Only", "AXRole": "AXMenuItem", "AXEnabled": true])]
        let extractor = MenuExtractor(environment: tree.environment(), submenuTimeout: 0.25, flattenTimeout: 1.0)

        let items = extractor.flattenMenuItems(from: bar)

        XCTAssertEqual(items.map(\.title), ["Only"])
        XCTAssertFalse(tree.timeouts.isEmpty)
        XCTAssertTrue(tree.timeouts.allSatisfy { $0 > 0 && $0 <= 0.25 })
    }
}
