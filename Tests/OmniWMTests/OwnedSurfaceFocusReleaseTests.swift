// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
@testable import OmniWM
import XCTest

@MainActor
final class OwnedSurfaceFocusReleaseTests: XCTestCase {
    func testClosingOneOfTwoOwnedWindowsKeepsOwnedFocus() throws {
        let fixture = try Fixture()
        let closing = fixture.ownedWindow()
        fixture.registry.registerWindowNumber(
            surfaceId: "remaining-utility",
            policy: SurfacePolicy(
                kind: .utility,
                hitTestPolicy: .frontmostInteractive,
                capturePolicy: .included,
                suppressesManagedFocusRecovery: true
            ),
            windowNumber: 912_001,
            frameProvider: { nil },
            visibilityProvider: { true }
        )
        XCTAssertTrue(fixture.controller.workspaceManager.recordOwnedSurfaceFocus())

        fixture.registry.windowWillClose(closing)

        XCTAssertEqual(fixture.controller.workspaceManager.nativeFocusOwner, .ownedSurface)
    }

    func testHoveringEitherWindowAfterLastOwnedWindowClosesFocusesIt() throws {
        for hoverFirst in [true, false] {
            var focusedTokens: [WindowToken] = []
            let fixture = try Fixture { focusedTokens.append($0) }
            let window = fixture.ownedWindow()
            XCTAssertTrue(fixture.controller.workspaceManager.recordOwnedSurfaceFocus())
            fixture.registry.windowWillClose(window)

            XCTAssertEqual(fixture.controller.workspaceManager.nativeFocusOwner, NativeFocusOwner.none)
            XCTAssertEqual(fixture.controller.workspaceManager.selectedManagedToken, fixture.first)
            let target = hoverFirst ? fixture.first : fixture.second
            let frame = hoverFirst ? fixture.firstFrame : fixture.secondFrame
            fixture.controller.mouseEventHandler.dispatchMouseMoved(at: frame.center)

            XCTAssertEqual(focusedTokens, [target])
        }
    }

    func testHoveringTheFocusedWindowDoesNotRequestFocusAgain() throws {
        var focusedTokens: [WindowToken] = []
        let fixture = try Fixture { focusedTokens.append($0) }

        fixture.controller.mouseEventHandler.dispatchMouseMoved(at: fixture.firstFrame.center)

        XCTAssertEqual(focusedTokens, [])
    }

    func testUnregisteringLastOwnedSurfaceReleasesStaleOwnedFocusOnHoverAndRecoveryCheck() throws {
        var focusedTokens: [WindowToken] = []
        let fixture = try Fixture { focusedTokens.append($0) }
        final class VisibilityState: @unchecked Sendable {
            var isVisible = true
        }
        let surfaceVisibility = VisibilityState()
        fixture.registry.registerWindowNumber(
            surfaceId: "transient-switcher",
            policy: SurfacePolicy(
                kind: .utility,
                hitTestPolicy: .frontmostInteractive,
                capturePolicy: .included,
                suppressesManagedFocusRecovery: true
            ),
            windowNumber: 912_002,
            frameProvider: { nil },
            visibilityProvider: { surfaceVisibility.isVisible }
        )
        XCTAssertTrue(fixture.controller.workspaceManager.recordOwnedSurfaceFocus())
        XCTAssertTrue(fixture.controller.shouldSuppressManagedFocusRecovery)

        surfaceVisibility.isVisible = false
        fixture.registry.unregister(surfaceId: "transient-switcher")

        XCTAssertFalse(fixture.controller.shouldSuppressManagedFocusRecovery)
        XCTAssertEqual(fixture.controller.workspaceManager.nativeFocusOwner, NativeFocusOwner.none)

        XCTAssertTrue(fixture.controller.workspaceManager.recordOwnedSurfaceFocus())
        fixture.controller.mouseEventHandler.dispatchMouseMoved(at: fixture.secondFrame.center)

        XCTAssertEqual(fixture.controller.workspaceManager.nativeFocusOwner, NativeFocusOwner.none)
        XCTAssertEqual(focusedTokens, [fixture.second])
    }

    func testOwnPidActivationWithoutOwnedWindowDoesNotBlockFocusFollowsMouse() throws {
        var focusedTokens: [WindowToken] = []
        let fixture = try Fixture { focusedTokens.append($0) }
        fixture.controller.hasStartedServices = true
        var factReads = 0
        fixture.controller.factResolver.factProvider = { _ in
            factReads += 1
            return nil
        }

        fixture.controller.workspaceNavigationHandler.clearManagedFocusAfterEmptyWorkspaceSwitch()
        let dispatched = fixture.controller.axEventHandler.handleAppActivation(
            pid: getpid(),
            source: .workspaceDidActivateApplication
        )

        XCTAssertFalse(dispatched)
        XCTAssertEqual(factReads, 0)
        XCTAssertEqual(fixture.controller.workspaceManager.nativeFocusOwner, NativeFocusOwner.none)

        fixture.controller.mouseEventHandler.dispatchMouseMoved(at: fixture.secondFrame.center)
        XCTAssertEqual(focusedTokens, [fixture.second])
    }

    func testStaleOwnPidActivationPreservesInFlightForeignManagedFocusRequestAndConfirmation() throws {
        let fixture = try Fixture()
        fixture.controller.hasStartedServices = true
        fixture.controller.eventIntake.open(sink: fixture.controller.eventInterpreter)
        defer { fixture.controller.eventIntake.close() }
        let secondEntry = try XCTUnwrap(fixture.controller.workspaceManager.entry(for: fixture.second))
        let secondAxRef = try XCTUnwrap(secondEntry.axRef)
        fixture.controller.factResolver.factProvider = { pid in
            guard pid == fixture.second.pid else { return nil }
            return FocusedWindowFact(axRef: secondAxRef, isFullscreen: false, isSystemModalSurface: false)
        }
        fixture.controller.axEventHandler.frontmostApplicationPIDProvider = { fixture.second.pid }

        fixture.controller.workspaceNavigationHandler.clearManagedFocusAfterEmptyWorkspaceSwitch()
        let request = try XCTUnwrap(fixture.controller.focusWindow(fixture.second))

        let ownDispatched = fixture.controller.axEventHandler.handleAppActivation(
            pid: getpid(),
            source: .workspaceDidActivateApplication
        )

        XCTAssertFalse(ownDispatched)
        XCTAssertEqual(fixture.controller.intentLedger.activeManagedRequest?.requestId, request.requestId)
        XCTAssertTrue(
            fixture.controller.workspaceManager.pendingManagedFocusMatches(
                token: fixture.second,
                workspaceId: secondEntry.workspaceId,
                requestId: request.requestId
            )
        )

        let foreignDispatched = fixture.controller.axEventHandler.handleAppActivation(
            pid: fixture.second.pid,
            source: .workspaceDidActivateApplication
        )
        fixture.controller.eventIntake.drainNow()

        XCTAssertTrue(foreignDispatched)
        XCTAssertNil(fixture.controller.intentLedger.activeManagedRequest)
        XCTAssertEqual(fixture.controller.workspaceManager.nativeManagedFocusToken, fixture.second)
    }

    func testWindowlessOwnPidFocusedWindowChangedAndNonExternalOriginDoNotClearNativeFocus() throws {
        let fixture = try Fixture()
        fixture.controller.hasStartedServices = true
        var factReads = 0
        fixture.controller.factResolver.factProvider = { _ in
            factReads += 1
            return nil
        }

        XCTAssertFalse(
            fixture.controller.axEventHandler.handleAppActivation(
                pid: getpid(),
                source: .focusedWindowChanged,
                origin: .external
            )
        )
        XCTAssertEqual(fixture.controller.workspaceManager.nativeManagedFocusToken, fixture.first)

        XCTAssertFalse(
            fixture.controller.axEventHandler.handleAppActivation(
                pid: getpid(),
                source: .workspaceDidActivateApplication,
                origin: .probe
            )
        )
        XCTAssertEqual(fixture.controller.workspaceManager.nativeManagedFocusToken, fixture.first)
        XCTAssertEqual(factReads, 0)
    }

    func testStaleOwnPidActivationDoesNotInvalidateInFlightForeignObservation() throws {
        let fixture = try Fixture()
        fixture.controller.hasStartedServices = true
        fixture.controller.eventIntake.open(sink: fixture.controller.eventInterpreter)
        defer { fixture.controller.eventIntake.close() }
        let secondEntry = try XCTUnwrap(fixture.controller.workspaceManager.entry(for: fixture.second))
        let secondAxRef = try XCTUnwrap(secondEntry.axRef)
        fixture.controller.factResolver.factProvider = { pid in
            guard pid == fixture.second.pid else { return nil }
            return FocusedWindowFact(axRef: secondAxRef, isFullscreen: false, isSystemModalSurface: false)
        }
        fixture.controller.axEventHandler.frontmostApplicationPIDProvider = { fixture.second.pid }

        let request = try XCTUnwrap(fixture.controller.focusWindow(fixture.second))
        let foreignDispatched = fixture.controller.axEventHandler.handleAppActivation(
            pid: fixture.second.pid,
            source: .workspaceDidActivateApplication
        )
        XCTAssertTrue(foreignDispatched)

        let ownDispatched = fixture.controller.axEventHandler.handleAppActivation(
            pid: getpid(),
            source: .workspaceDidActivateApplication
        )
        XCTAssertFalse(ownDispatched)
        XCTAssertEqual(fixture.controller.intentLedger.activeManagedRequest?.requestId, request.requestId)

        fixture.controller.eventIntake.drainNow()

        XCTAssertNil(fixture.controller.intentLedger.activeManagedRequest)
        XCTAssertEqual(fixture.controller.workspaceManager.nativeManagedFocusToken, fixture.second)
    }
}

@MainActor
private struct Fixture {
    let controller: WMController
    let registry = OwnedWindowRegistry(surfaceCoordinator: SurfaceCoordinator())
    let first: WindowToken
    let second: WindowToken
    let firstFrame: CGRect
    let secondFrame: CGRect

    init(recordFocus: @escaping (WindowToken) -> Void = { _ in }) throws {
        controller = WindowAdmissionTestSupport.controller(
            prefix: "OwnedSurfaceFocusReleaseTests",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { pid, windowId, _ in
                    recordFocus(WindowToken(pid: pid, windowId: Int(windowId)))
                },
                raiseWindow: { _ in }
            ),
            ownedWindowRegistry: registry
        )
        let workspaceId = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        _ = controller.workspaceManager.focusWorkspace(named: "1")
        controller.setFocusFollowsMouse(true)
        controller.niriLayoutHandler.enableNiriLayout()
        let visibleFrame = try XCTUnwrap(controller.workspaceManager.monitor(for: workspaceId)).visibleFrame
        firstFrame = CGRect(x: visibleFrame.minX + 40, y: visibleFrame.minY + 40, width: 220, height: 150)
        secondFrame = firstFrame.offsetBy(dx: 300, dy: 0)
        first = try Self.addWindow(pid: 912_101, frame: firstFrame, to: workspaceId, controller: controller)
        second = try Self.addWindow(pid: 912_102, frame: secondFrame, to: workspaceId, controller: controller)
        XCTAssertTrue(controller.workspaceManager.confirmManagedFocus(
            first,
            in: workspaceId,
            activateWorkspaceOnMonitor: false
        ))
    }

    func ownedWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 10, height: 10),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        registry.register(window)
        return window
    }

    private static func addWindow(
        pid: pid_t,
        frame: CGRect,
        to workspaceId: WorkspaceDescriptor.ID,
        controller: WMController
    ) throws -> WindowToken {
        let windowId = Int(pid) + 100
        let token = controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: workspaceId
        )
        let node = try XCTUnwrap(controller.niriEngine?.addWindow(token: token, to: workspaceId, afterSelection: nil))
        node.frame = frame
        node.renderedFrame = frame
        return token
    }
}
