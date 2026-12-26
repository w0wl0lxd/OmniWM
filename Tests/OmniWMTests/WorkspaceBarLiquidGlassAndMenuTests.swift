// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import OmniWMIPC
import SwiftUI
import XCTest

@MainActor
final class WorkspaceBarLiquidGlassAndMenuTests: XCTestCase {
    private let mainMonitor = Monitor.ID(displayId: 1)
    private let sideMonitor = Monitor.ID(displayId: 2)
    private let ws1 = WorkspaceDescriptor.ID()
    private let ws2 = WorkspaceDescriptor.ID()
    private let ws3 = WorkspaceDescriptor.ID()
    private let windowA = WindowToken(pid: 41, windowId: 101)
    private let windowB = WindowToken(pid: 42, windowId: 102)
    private let windowC = WindowToken(pid: 43, windowId: 103)

    private func makeFacts(
        displays: Int = 2,
        focusedWorkspace: WorkspaceDescriptor.ID? = nil
    ) -> WorkspaceBarMenuFacts {
        let all = [
            WorkspaceBarMenuFacts.Display(
                id: mainMonitor,
                name: "Main",
                workspaces: [.init(id: ws1, name: "1"), .init(id: ws2, name: "2")]
            ),
            WorkspaceBarMenuFacts.Display(
                id: sideMonitor,
                name: "Side",
                workspaces: [.init(id: ws3, name: "3")]
            )
        ]
        return WorkspaceBarMenuFacts(
            displays: Array(all.prefix(displays)),
            focusedWindowWorkspaceId: focusedWorkspace,
            scratchpadSlots: [.init(index: 1, name: "Scratchpad 1")]
        )
    }

    private func makeTestIcon(size: CGSize = CGSize(width: 64, height: 64)) -> NSImage {
        NSImage(size: size)
    }

    private func makeGroupedWorkspaceItem(iconA: NSImage, iconC: NSImage) -> WorkspaceBarItem {
        let tiledItem = WorkspaceBarWindowItem(
            id: windowA,
            handle: WindowHandle(id: windowA),
            windowId: windowA.windowId,
            appName: "Ghostty",
            bundleId: "com.mitchellh.ghostty",
            icon: iconA,
            isFocused: true,
            windowCount: 2,
            hiddenWindowCount: 1,
            allWindows: [
                WorkspaceBarWindowInfo(
                    id: windowA,
                    handle: WindowHandle(id: windowA),
                    windowId: windowA.windowId,
                    title: "Main",
                    isFocused: true,
                    isAppHidden: false
                ),
                WorkspaceBarWindowInfo(
                    id: windowB,
                    handle: WindowHandle(id: windowB),
                    windowId: windowB.windowId,
                    title: "Logs",
                    isFocused: false,
                    isAppHidden: true
                )
            ]
        )
        let floatingItem = WorkspaceBarWindowItem(
            id: windowC,
            handle: WindowHandle(id: windowC),
            windowId: windowC.windowId,
            appName: "Calculator",
            bundleId: "com.apple.calculator",
            icon: iconC,
            isFocused: false,
            windowCount: 1,
            hiddenWindowCount: 0,
            allWindows: []
        )
        return WorkspaceBarItem(
            id: ws1,
            name: "1",
            rawName: "1",
            isFocused: true,
            tiledWindows: [tiledItem],
            floatingWindows: [floatingItem]
        )
    }

    func testGlassTintOpacityClampsAndScalesLinearly() {
        XCTAssertEqual(WorkspaceBarSurfaceFill<Capsule>.glassTintOpacity(for: -0.5), 0)
        XCTAssertEqual(WorkspaceBarSurfaceFill<Capsule>.glassTintOpacity(for: 0), 0)
        XCTAssertEqual(
            WorkspaceBarSurfaceFill<Capsule>.glassTintOpacity(for: 0.5),
            WorkspaceBarSurfaceFill<Capsule>.maxGlassTintOpacity * 0.5,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            WorkspaceBarSurfaceFill<Capsule>.glassTintOpacity(for: 1.5),
            WorkspaceBarSurfaceFill<Capsule>.maxGlassTintOpacity,
            accuracy: 0.0001
        )
        XCTAssertNil(WorkspaceBarSurfaceFill<Capsule>.glassTintColor(for: 0, colorScheme: .dark))
        XCTAssertNotNil(WorkspaceBarSurfaceFill<Capsule>.glassTintColor(for: 0.4, colorScheme: .dark))
        XCTAssertNotNil(WorkspaceBarSurfaceFill<Capsule>.glassTintColor(for: 0.4, colorScheme: .light))
    }

    func testMaterialBarHostsLiquidGlassSurfaceWithoutCrashing() {
        for opacity in [0.0, 0.4] {
            let model = WorkspaceBarModel(snapshot: WorkspaceBarSnapshot(
                projection: WorkspaceBarProjection(items: [], scratchpads: []),
                backgroundOpacity: opacity,
                barHeight: 32
            ))
            let frame = CGRect(x: 0, y: 0, width: 120, height: 32)
            let hosting = NSHostingView(
                rootView: WorkspaceBarView(
                    model: model,
                    motionPolicy: MotionPolicy(animationsEnabled: false)
                )
                .frame(width: frame.width, height: frame.height)
            )
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            XCTAssertEqual(model.snapshot.backgroundStyle, .material)
            XCTAssertEqual(hosting.bounds.size, frame.size)
            withExtendedLifetime(window) {}
        }
    }

    func testShellMenuTargetParsesWorkspaceWindowsAndExistingTargets() {
        let workspace = makeGroupedWorkspaceItem(iconA: makeTestIcon(), iconC: makeTestIcon())
        let snapshot = WorkspaceBarSnapshot(
            projection: WorkspaceBarProjection(items: [workspace], scratchpads: []),
            backgroundOpacity: 0.3,
            barHeight: 32
        )
        let resolve = { (text: String) in
            WorkspaceBarManager.shellMenuTarget(
                text,
                sessionToken: "session",
                snapshot: snapshot,
                workspaceId: { $0 == "1" ? self.ws1 : nil }
            )
        }
        let encoded = IPCWindowOpaqueID.encode(
            pid: windowA.pid,
            windowId: windowA.windowId,
            sessionToken: "session"
        )

        XCTAssertEqual(resolve("workspace-windows 1"), .workspaceWindows(ws1))
        XCTAssertEqual(resolve("workspace 1"), .hit(.workspace(ws1)))
        XCTAssertEqual(resolve("window \(encoded)"), .hit(.window(ws1, windowA)))
        XCTAssertEqual(resolve("scratchpad 1"), .hit(.scratchpad(1)))
        XCTAssertNil(resolve("workspace-windows 9"))
        XCTAssertNil(resolve("unknown 1"))
    }

    func testWorkspaceWindowsMenuListsWindowsWithBadgesIconsAndWorkspaceActions() {
        let iconA = WorkspaceBarMenuIcon(image: makeTestIcon())
        let iconB = WorkspaceBarMenuIcon(image: makeTestIcon())
        let target = WorkspaceBarWorkspaceMenuTarget(
            id: ws2, monitorId: mainMonitor, isConfigured: true, hasWindows: true, layout: .niri
        )
        let entries = [
            WorkspaceBarWorkspaceWindowEntry(
                token: windowA, appName: "Ghostty", title: "nix-macos",
                isFocused: true, isAppHidden: false, isFloating: false, icon: iconA
            ),
            WorkspaceBarWorkspaceWindowEntry(
                token: windowB, appName: "Safari", title: "Safari",
                isFocused: false, isAppHidden: true, isFloating: true, icon: iconB
            )
        ]

        let items = WorkspaceBarMenuBuilder.workspaceWindowsMenu(
            workspaceName: "Code", target: target, windows: entries, facts: makeFacts(focusedWorkspace: ws1)
        )

        XCTAssertEqual(items[0], .header("Code"))
        XCTAssertEqual(items[1], .focusWindow("Ghostty — nix-macos", windowA, isChecked: true, icon: iconA))
        XCTAssertEqual(items[2], .focusWindow("Safari (Floating, Hidden)", windowB, isChecked: false, icon: iconB))
        XCTAssertEqual(items[3], .separator)
        XCTAssertEqual(items[4], .action("Switch to Workspace", .focusWorkspace(ws2)))
        XCTAssertEqual(items[5], .action("Move Focused Window Here", .moveFocusedWindow(toWorkspace: ws2)))
        XCTAssertEqual(items[6], .action("Rename…", .renameWorkspace(ws2)))
    }

    func testWorkspaceWindowsMenuShowsEmptyHeaderWhenWorkspaceHasNoWindows() {
        let target = WorkspaceBarWorkspaceMenuTarget(
            id: ws1,
            monitorId: mainMonitor,
            isConfigured: true,
            hasWindows: false,
            layout: .dwindle
        )
        let items = WorkspaceBarMenuBuilder.workspaceWindowsMenu(
            workspaceName: "Empty", target: target, windows: [], facts: makeFacts(focusedWorkspace: ws1)
        )

        XCTAssertEqual(items[0], .header("Empty"))
        XCTAssertEqual(items[1], .header("No Windows"))
        XCTAssertEqual(items[2], .separator)
        XCTAssertEqual(items[3], .action("Switch to Workspace", .focusWorkspace(ws1)))
    }

    func testWorkspaceMenuIncludesWindowsSubmenuOnlyWhenWindowsAreProvided() {
        let target = WorkspaceBarWorkspaceMenuTarget(
            id: ws2, monitorId: mainMonitor, isConfigured: true, hasWindows: true, layout: .niri
        )
        let withoutWindows = WorkspaceBarMenuBuilder.workspaceMenu(for: target, facts: makeFacts())
        XCTAssertFalse(withoutWindows.contains {
            if case let .submenu(title, _, _, _) = $0 { return title.hasPrefix("Windows") }
            return false
        })

        let icon = WorkspaceBarMenuIcon(image: makeTestIcon())
        let withWindows = WorkspaceBarMenuBuilder.workspaceMenu(
            for: target,
            facts: makeFacts(),
            windows: [
                WorkspaceBarWorkspaceWindowEntry(
                    token: windowA, appName: "Finder", title: "Downloads",
                    isFocused: true, isAppHidden: false, isFloating: false, icon: icon
                )
            ]
        )
        XCTAssertTrue(withWindows.contains(
            .submenu("Windows (1)", [.focusWindow("Finder — Downloads", windowA, isChecked: true, icon: icon)])
        ))
    }

    func testWorkspaceWindowEntriesExpandGroupedTiledAndFloatingWindows() {
        let iconA = makeTestIcon()
        let iconC = makeTestIcon()
        let entries = WorkspaceBarManager.workspaceWindowEntries(
            for: makeGroupedWorkspaceItem(iconA: iconA, iconC: iconC)
        )

        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries[0].token, windowA)
        XCTAssertEqual(entries[0].menuTitle, "Ghostty — Main")
        XCTAssertTrue(entries[0].isFocused)
        XCTAssertFalse(entries[0].isFloating)
        XCTAssertTrue(entries[0].icon?.image === iconA)

        XCTAssertEqual(entries[1].token, windowB)
        XCTAssertEqual(entries[1].menuTitle, "Ghostty — Logs (Hidden)")
        XCTAssertFalse(entries[1].isFocused)
        XCTAssertTrue(entries[1].isAppHidden)

        XCTAssertEqual(entries[2].token, windowC)
        XCTAssertEqual(entries[2].menuTitle, "Calculator (Floating)")
        XCTAssertTrue(entries[2].isFloating)
        XCTAssertTrue(entries[2].icon?.image === iconC)
    }

    func testMenuPresenterBuildsNativeNSMenuWithSixteenPointIconsAndSelections() throws {
        let presenter = WorkspaceBarMenuPresenter()
        let rawIcon = makeTestIcon(size: CGSize(width: 64, height: 64))
        let icon = WorkspaceBarMenuIcon(image: rawIcon)
        let menu = presenter.makeMenu([
            .header("Code"),
            .focusWindow("Ghostty — Main", windowA, isChecked: true, icon: icon),
            .separator,
            .action("Switch to Workspace", .focusWorkspace(ws1)),
            .submenu("Windows (1)", [.focusWindow("Safari", windowB, isChecked: false, icon: icon)])
        ])

        XCTAssertEqual(menu.items.count, 5)
        XCTAssertFalse(menu.autoenablesItems)

        let windowItem = menu.items[1]
        XCTAssertEqual(windowItem.title, "Ghostty — Main")
        XCTAssertEqual(windowItem.state, .on)
        XCTAssertEqual(windowItem.image?.size, WorkspaceBarMenuPresenter.menuIconSize)
        XCTAssertEqual(rawIcon.size, CGSize(width: 64, height: 64))
        XCTAssertEqual(presenter.selection(for: windowItem), .focusWindow(windowA))

        XCTAssertEqual(presenter.selection(for: menu.items[3]), .action(.focusWorkspace(ws1)))

        let submenuItem = try XCTUnwrap(menu.items[4].submenu?.items.first)
        XCTAssertEqual(submenuItem.image?.size, WorkspaceBarMenuPresenter.menuIconSize)
        XCTAssertEqual(presenter.selection(for: submenuItem), .focusWindow(windowB))
    }

    func testMenuAnchorLocationDropsBelowTopBarOnNotchedDisplayCoordinates() {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 1080, width: 1728, height: 34),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let nonFlipped = NSView(frame: CGRect(x: 0, y: 0, width: 1728, height: 34))
        window.contentView = nonFlipped
        let pillScreenFrame = CGRect(x: 120, y: 1082, width: 48, height: 30)

        let nonFlippedPoint = WorkspaceBarManager.menuAnchorLocation(
            for: pillScreenFrame, in: nonFlipped, window: window
        )
        XCTAssertEqual(nonFlippedPoint.x, 120, accuracy: 0.5)
        XCTAssertEqual(nonFlippedPoint.y, 2, accuracy: 0.5)

        let flipped = FlippedTestView(frame: CGRect(x: 0, y: 0, width: 1728, height: 34))
        window.contentView = flipped
        let flippedPoint = WorkspaceBarManager.menuAnchorLocation(
            for: pillScreenFrame, in: flipped, window: window
        )
        XCTAssertEqual(flippedPoint.x, 120, accuracy: 0.5)
        XCTAssertEqual(flippedPoint.y, 32, accuracy: 0.5)
        withExtendedLifetime(window) {}
    }
}

private final class FlippedTestView: NSView {
    override var isFlipped: Bool {
        true
    }
}
