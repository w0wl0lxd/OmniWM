// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import OmniWMIPC
import os
import XCTest

@MainActor
final class IPCWindowFlagsChannelTests: XCTestCase {
    func testWindowFlagChangesPublishWindowsChanged() {
        let token = WindowToken(pid: 801, windowId: 1)
        let workspaceId = WorkspaceDescriptor.ID()
        let emptyScene = DesiredSurfaceScene()
        func flags(
            mode: TrackedWindowMode = .tiling,
            isFullscreen: Bool = false,
            scratchpadIndex: Int? = nil
        ) -> [WindowToken: DesiredWindowFlags] {
            [
                token: DesiredWindowFlags(
                    workspaceId: workspaceId,
                    mode: mode,
                    layoutReason: .standard,
                    isFullscreen: isFullscreen,
                    isHidden: false,
                    scratchpadIndex: scratchpadIndex
                )
            ]
        }
        let resting = flags()

        XCTAssertEqual(
            WMController.workspaceDataChannels(
                from: emptyScene,
                to: emptyScene,
                previousWindowFlags: resting,
                desiredWindowFlags: resting
            ),
            []
        )
        XCTAssertEqual(
            WMController.workspaceDataChannels(
                from: emptyScene,
                to: emptyScene,
                previousWindowFlags: resting,
                desiredWindowFlags: flags(mode: .floating)
            ),
            [.windowsChanged]
        )
        XCTAssertEqual(
            WMController.workspaceDataChannels(
                from: emptyScene,
                to: emptyScene,
                previousWindowFlags: resting,
                desiredWindowFlags: flags(isFullscreen: true)
            ),
            [.windowsChanged]
        )
        XCTAssertEqual(
            WMController.workspaceDataChannels(
                from: emptyScene,
                to: emptyScene,
                previousWindowFlags: resting,
                desiredWindowFlags: flags(scratchpadIndex: 0)
            ),
            [.windowsChanged]
        )
    }

    func testPublishWorkspaceDataChangesQueuesAWindowsChangedEvent() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "IPCWindowFlagsChannelTests")
        let bridge = IPCApplicationBridge(
            controller: controller,
            appVersion: "0.0.0-test",
            sessionToken: "session",
            authorizationToken: "token"
        )
        addTeardownBlock { await bridge.shutdown() }
        controller.ipcApplicationBridge = bridge
        let registration = await bridge.registerStream(for: .windowsChanged)
        var iterator = registration.stream.makeAsyncIterator()
        let changedFlags: [WindowToken: DesiredWindowFlags] = [
            WindowToken(pid: 802, windowId: 2): DesiredWindowFlags(
                workspaceId: WorkspaceDescriptor.ID(),
                mode: .floating,
                layoutReason: .standard,
                isFullscreen: false,
                isHidden: false,
                scratchpadIndex: nil
            )
        ]

        controller.publishWorkspaceDataChanges(
            from: DesiredSurfaceScene(),
            to: DesiredSurfaceScene(),
            previousWindowFlags: nil,
            desiredWindowFlags: changedFlags
        )
        let event = await iterator.next()

        XCTAssertEqual(event?.channel, .windowsChanged)
    }

    func testFloatingWindowTitleChangePublishesWindowsChangedWhenBarsHideFloatingWindows() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "IPCWindowTitleChannelTests")
        let bridge = IPCApplicationBridge(
            controller: controller,
            appVersion: "0.0.0-test",
            sessionToken: "session",
            authorizationToken: "token"
        )
        addTeardownBlock { await bridge.shutdown() }
        controller.ipcApplicationBridge = bridge
        let monitor = Monitor(
            id: .init(displayId: 1),
            displayId: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            hasNotch: false,
            name: "Main",
            isMain: true
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        controller.settings.workspaceBar.showFloatingWindows = false

        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let pid: pid_t = 909_101
        let windowId = 909_201
        let token = WindowToken(pid: pid, windowId: windowId)
        _ = controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: token),
            pid: pid,
            windowId: windowId,
            to: workspaceId,
            mode: .floating,
            managedReplacementMetadata: ManagedReplacementMetadata(
                bundleId: "com.example.floating",
                workspaceId: workspaceId,
                mode: .floating,
                role: nil,
                subrole: nil,
                title: "Initial",
                windowLevel: 0,
                parentWindowId: nil,
                frame: nil
            )
        )
        let currentTitle = OSAllocatedUnfairLock(initialState: "Initial")
        controller.axEventHandler.windowTitleProvider = { _ in
            currentTitle.withLock { $0 }
        }

        let registration = await bridge.registerStream(for: .windowsChanged)
        let firstEvent = Task { @MainActor in
            var iterator = registration.stream.makeAsyncIterator()
            return await iterator.next()
        }
        currentTitle.withLock { $0 = "Updated" }
        controller.axEventHandler.handleWindowTitleChanged(windowId: UInt32(windowId), pid: pid)

        let event = await firstEvent.value
        XCTAssertEqual(event?.channel, .windowsChanged)
    }

    func testExcludedBundleTitleChangePublishesWindowsChanged() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "IPCExcludedBundleTitleTests")
        let bridge = IPCApplicationBridge(
            controller: controller,
            appVersion: "0.0.0-test",
            sessionToken: "session",
            authorizationToken: "token"
        )
        addTeardownBlock { await bridge.shutdown() }
        controller.ipcApplicationBridge = bridge
        let monitor = Monitor(
            id: .init(displayId: 1),
            displayId: 1,
            frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            hasNotch: false,
            name: "Main",
            isMain: true
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let excludedBundle = "com.example.excluded"
        controller.settings.workspaceBar.addExcludedBundleID(excludedBundle)

        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let pid: pid_t = 909_102
        let windowId = 909_202
        let token = WindowToken(pid: pid, windowId: windowId)
        _ = controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: token),
            pid: pid,
            windowId: windowId,
            to: workspaceId,
            mode: .tiling,
            managedReplacementMetadata: ManagedReplacementMetadata(
                bundleId: excludedBundle,
                workspaceId: workspaceId,
                mode: .tiling,
                role: nil,
                subrole: nil,
                title: "Initial",
                windowLevel: 0,
                parentWindowId: nil,
                frame: nil
            )
        )
        let currentTitle = OSAllocatedUnfairLock(initialState: "Initial")
        controller.axEventHandler.windowTitleProvider = { _ in
            currentTitle.withLock { $0 }
        }

        let registration = await bridge.registerStream(for: .windowsChanged)
        let firstEvent = Task { @MainActor in
            var iterator = registration.stream.makeAsyncIterator()
            return await iterator.next()
        }
        currentTitle.withLock { $0 = "Updated" }
        controller.axEventHandler.handleWindowTitleChanged(windowId: UInt32(windowId), pid: pid)

        let event = await firstEvent.value
        XCTAssertEqual(event?.channel, .windowsChanged)
    }
}
