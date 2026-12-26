// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class HeldCloseFocusTests: XCTestCase {
    func testAFocusedCreateThatCannotReplaceAHeldCloseKeepsFocusAfterTheFlush() async throws {
        for source in [ActivationEventSource.focusedWindowChanged, .workspaceDidActivateApplication] {
            let fixture = try NiriInitialPlacementFixture()
            let handler = fixture.handler
            let manager = fixture.manager
            defer {
                handler.resetManagedReplacementState()
                fixture.controller.deadlineWheel.stop()
                fixture.stop()
            }
            handler.visibleWindowInfoProvider = { [] }
            handler.processWindowFramesProvider = { _ in nil }

            let bundleId = "com.omniwm.tests.held-close"
            let peer = fixture.window(bundleId: bundleId)
            let pid = peer.token.pid
            let closing = fixture.window(pid: pid, bundleId: bundleId)
            let created = fixture.window(
                pid: pid, bundleId: bundleId, frame: CGRect(x: 40, y: 40, width: 500, height: 400)
            )
            fixture.controller.factResolver.factProvider = { _ in
                FocusedWindowFact(axRef: created.axRef, isFullscreen: false, isSystemModalSurface: false)
            }
            for window in [peer, closing] {
                await fixture.admit(window)
            }
            _ = try fixture.plan()
            try fixture.focus(closing)

            handler.handleWindowDestroyed(
                windowId: closing.windowId, pidHint: pid, evidence: .windowClosed, windowInfo: nil
            )
            XCTAssertTrue(handler.hasPendingManagedReplacementDestroy(closing.token))

            fixture.captureCreate(created)
            fixture.finishViaFocus(created, source: source)
            XCTAssertEqual(manager.entry(for: created.token)?.mode, .tiling)
            XCTAssertTrue(handler.hasPendingManagedReplacementDestroy(closing.token))
            try applyWindowActivation(in: fixture)
            XCTAssertEqual(focusedToken(manager), created.token, "\(source)")

            handler.flushManagedReplacementBurst(for: .init(pid: pid, workspaceId: fixture.source))
            XCTAssertNil(manager.entry(for: closing.token))
            try applyWindowActivation(in: fixture)
            fixture.controller.ensureFocusedTokenValid(in: fixture.source)

            XCTAssertNil(fixture.engine.findNode(for: closing.token, in: fixture.source))
            XCTAssertNotNil(manager.entry(for: peer.token))
            let node = try XCTUnwrap(fixture.engine.findNode(for: created.token, in: fixture.source))
            XCTAssertEqual(manager.niriViewportState(for: fixture.source).selectedNodeId, node.id)
            XCTAssertEqual(focusedToken(manager), created.token, "\(source)")
            XCTAssertFalse(fixture.base.focusRecorder.operations.contains { $0.hasSuffix(" \(peer.windowId)") })
            XCTAssertEqual(manager.invariantViolationCountsDump(), "clean")
        }
    }

    private func focusedToken(_ manager: WorkspaceManager) -> WindowToken? {
        manager.pendingFocusedToken ?? manager.nativeManagedFocusToken
    }

    private func applyWindowActivation(in fixture: NiriInitialPlacementFixture) throws {
        guard let token = try fixture.plan().activatedWindow else { return }
        fixture.controller.layoutRefreshController.applyAnimationDirectives(
            [.activateWindow(token: token)], workspaceId: fixture.source,
            focusSeqAccepted: true, suppressWindowActivation: false, controller: fixture.controller
        )
    }
}
