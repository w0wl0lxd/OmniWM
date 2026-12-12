// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
@testable import OmniWM
import XCTest

final class NativeMenuBarOverflowTests: XCTestCase {
    private struct Node {
        var identifier: String?
        var frame: CGRect?
        var children: [Node] = []
    }

    private func overflow(_ menuBars: [Node]) -> NativeMenuBarOverflow {
        NativeMenuBarOverflow(NativeMenuBarOverflow.Tree(
            menuBars: { menuBars },
            children: \.children,
            identifier: \.identifier,
            frame: \.frame
        ))
    }

    private func item(_ x: CGFloat, y: CGFloat = 0, width: CGFloat = 32) -> Node {
        Node(frame: CGRect(x: x, y: y, width: width, height: 33))
    }

    private let barLeftOfNotch = CGRect(x: 0, y: 0, width: 656, height: 33)

    func testExpandedOverflowCoversABarItsItemsLandOn() {
        let expanded = overflow([Node(children: [
            item(431.5),
            item(605.5),
            Node(
                identifier: NativeMenuBarOverflow.expandedIndicator,
                frame: CGRect(x: 898, y: 1, width: 18, height: 30)
            ),
            item(923)
        ])])

        XCTAssertTrue(expanded.covers(barLeftOfNotch))
        XCTAssertFalse(expanded.covers(barLeftOfNotch.offsetBy(dx: 0, dy: 1440)))
    }

    func testCollapsedOverflowLeavesTheBarAlone() {
        let collapsed = overflow([Node(children: [
            item(431.5),
            Node(identifier: "menu-bar-overflow-indicator", frame: CGRect(x: 898, y: 1, width: 18, height: 30)),
            item(923)
        ])])

        XCTAssertEqual(collapsed, NativeMenuBarOverflow())
        XCTAssertFalse(collapsed.covers(barLeftOfNotch))
    }

    func testExpandedOverflowRightOfTheNotchLeavesTheBarAlone() {
        let expanded = overflow([Node(children: [
            Node(
                identifier: NativeMenuBarOverflow.expandedIndicator,
                frame: CGRect(x: 898, y: 1, width: 18, height: 30)
            ),
            item(923),
            item(965),
            Node(frame: .zero)
        ])])

        XCTAssertEqual(expanded.itemFrames.count, 3)
        XCTAssertFalse(expanded.covers(barLeftOfNotch))
    }

    func testOnlyTheExpandedMenuBarCounts() {
        let external = Node(children: [item(-900, y: -1440), item(-500, y: -1440)])
        let builtIn = Node(children: [
            item(500),
            Node(
                identifier: NativeMenuBarOverflow.expandedIndicator,
                frame: CGRect(x: 898, y: 1, width: 18, height: 30)
            )
        ])

        let mixed = overflow([external, builtIn])

        XCTAssertTrue(mixed.covers(barLeftOfNotch))
        XCTAssertFalse(mixed.covers(CGRect(x: -939, y: -1440, width: 1712, height: 30)))
    }

    @MainActor
    func testWatcherRetriesAttachingWhenAgentLaunchesAfterFirstCheck() async {
        final class RetryBox: @unchecked Sendable {
            var agentAvailable = false
            var observerInstallAttempts = 0
            var allowObserverInstall = false
            var teardowns = 0
        }

        let box = RetryBox()
        let changed = expectation(description: "overflow published after MenuBarAgent attaches")
        let expandedFrame = CGRect(x: 120, y: 0, width: 40, height: 33)
        let watcher = NativeMenuBarOverflowWatcher(
            lookupAgent: { box.agentAvailable ? NSRunningApplication.current : nil },
            installObserver: { _, _ in
                box.observerInstallAttempts += 1
                guard box.allowObserverInstall else { return nil }
                return { box.teardowns += 1 }
            },
            readOverflow: { _ in NativeMenuBarOverflow(itemFrames: [expandedFrame]) }
        )
        watcher.onChange = { changed.fulfill() }
        defer { watcher.setActive(false) }

        watcher.setActive(true)
        XCTAssertEqual(box.observerInstallAttempts, 0)

        box.agentAvailable = true
        watcher.setActive(true)
        XCTAssertEqual(box.observerInstallAttempts, 1)

        box.allowObserverInstall = true
        watcher.setActive(true)
        XCTAssertEqual(box.observerInstallAttempts, 2)
        await fulfillment(of: [changed], timeout: failureBound)
        XCTAssertTrue(watcher.overflow.covers(barLeftOfNotch))

        watcher.setActive(false)
        XCTAssertEqual(box.teardowns, 1)
    }

    @MainActor
    func testWatcherReattachesWhenAgentDisappearsOrChangesPID() async {
        final class FakeRunningApplication: NSRunningApplication, @unchecked Sendable {
            private let fakePID: pid_t
            init(pid: pid_t) {
                fakePID = pid
                super.init()
            }

            override var processIdentifier: pid_t {
                fakePID
            }

            override var isTerminated: Bool {
                false
            }
        }

        final class AgentBox: @unchecked Sendable {
            var current: NSRunningApplication?
            init(_ initial: NSRunningApplication?) {
                current = initial
            }
        }

        let agentBox = AgentBox(FakeRunningApplication(pid: 101))
        var installedPIDs: [pid_t] = []
        var teardowns = 0
        let firstOverflow = expectation(description: "initial agent overflow published")
        let replacedOverflow = expectation(description: "replacement agent overflow published")
        let clearedOverflow = expectation(description: "overflow cleared when agent disappears")
        let frame101 = CGRect(x: 100, y: 0, width: 40, height: 33)
        let frame202 = CGRect(x: 200, y: 0, width: 40, height: 33)

        let watcher = NativeMenuBarOverflowWatcher(
            lookupAgent: { agentBox.current },
            installObserver: { pid, _ in
                installedPIDs.append(pid)
                return { teardowns += 1 }
            },
            readOverflow: { pid in
                NativeMenuBarOverflow(itemFrames: [pid == 101 ? frame101 : frame202])
            }
        )
        defer { watcher.setActive(false) }

        watcher.onChange = { firstOverflow.fulfill() }
        watcher.setActive(true)
        await fulfillment(of: [firstOverflow], timeout: failureBound)
        XCTAssertEqual(installedPIDs, [101])
        XCTAssertEqual(watcher.overflow, NativeMenuBarOverflow(itemFrames: [frame101]))

        watcher.onChange = { replacedOverflow.fulfill() }
        agentBox.current = FakeRunningApplication(pid: 202)
        watcher.reconcileAgent()
        await fulfillment(of: [replacedOverflow], timeout: failureBound)
        XCTAssertEqual(installedPIDs, [101, 202])
        XCTAssertEqual(teardowns, 1)
        XCTAssertEqual(watcher.overflow, NativeMenuBarOverflow(itemFrames: [frame202]))

        watcher.onChange = { clearedOverflow.fulfill() }
        agentBox.current = nil
        watcher.reconcileAgent()
        await fulfillment(of: [clearedOverflow], timeout: failureBound)
        XCTAssertEqual(installedPIDs, [101, 202])
        XCTAssertEqual(teardowns, 2)
        XCTAssertEqual(watcher.overflow, NativeMenuBarOverflow())
    }
}
