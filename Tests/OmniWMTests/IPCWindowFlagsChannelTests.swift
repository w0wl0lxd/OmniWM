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
        func scene(
            mode: TrackedWindowMode = .tiling,
            isFullscreen: Bool = false,
            scratchpadIndex: Int? = nil
        ) -> DesiredSurfaceScene {
            var scene = DesiredSurfaceScene()
            scene.windowFlags = [
                token: DesiredWindowFlags(
                    workspaceId: workspaceId,
                    mode: mode,
                    layoutReason: .standard,
                    isFullscreen: isFullscreen,
                    isHidden: false,
                    scratchpadIndex: scratchpadIndex
                )
            ]
            return scene
        }
        let resting = scene()

        XCTAssertEqual(WMController.workspaceDataChannels(from: resting, to: resting), [])
        XCTAssertEqual(WMController.workspaceDataChannels(from: resting, to: scene(mode: .floating)), [.windowsChanged])
        XCTAssertEqual(
            WMController.workspaceDataChannels(from: resting, to: scene(isFullscreen: true)),
            [.windowsChanged]
        )
        XCTAssertEqual(
            WMController.workspaceDataChannels(from: resting, to: scene(scratchpadIndex: 0)),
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
        var changed = DesiredSurfaceScene()
        changed.windowFlags = [
            WindowToken(pid: 802, windowId: 2): DesiredWindowFlags(
                workspaceId: WorkspaceDescriptor.ID(),
                mode: .floating,
                layoutReason: .standard,
                isFullscreen: false,
                isHidden: false,
                scratchpadIndex: nil
            )
        ]

        controller.publishWorkspaceDataChanges(from: DesiredSurfaceScene(), to: changed)
        let event = await iterator.next()

        XCTAssertEqual(event?.channel, .windowsChanged)
    }
}
