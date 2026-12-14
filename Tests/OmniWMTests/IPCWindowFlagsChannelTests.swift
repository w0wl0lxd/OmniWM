// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import OmniWMIPC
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
}
