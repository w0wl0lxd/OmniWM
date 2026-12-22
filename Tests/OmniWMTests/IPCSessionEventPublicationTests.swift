// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Darwin
import Foundation
@testable import OmniWM
import OmniWMIPC
import Synchronization
import XCTest

@MainActor
final class IPCSessionEventPublicationTests: XCTestCase {
    private struct Fixture {
        let controller: WMController
        let monitor: Monitor
        let ws1: WorkspaceDescriptor.ID
        let ws2: WorkspaceDescriptor.ID
        let token: WindowToken
    }

    func testWorkspaceOnlySwitchReportsInteractionWorkspaceWithoutFocusChange() throws {
        let fixture = try makeFixture()
        let dispatcher = FocusNotificationDispatcher(controller: fixture.controller)
        dispatcher.notifyFocusChangesIfNeeded()

        XCTAssertTrue(fixture.controller.workspaceManager.setActiveWorkspace(fixture.ws2, on: fixture.monitor.id))

        XCTAssertEqual(
            dispatcher.notifyFocusChangesIfNeeded(),
            .init(focusChanged: false, workspaceChanged: true, monitorChanged: false)
        )
        XCTAssertEqual(
            dispatcher.notifyFocusChangesIfNeeded(),
            .init(focusChanged: false, workspaceChanged: false, monitorChanged: false)
        )
        XCTAssertEqual(fixture.controller.workspaceManager.nativeManagedFocusToken, fixture.token)
    }

    func testClearingNativeFocusAfterEmptySwitchReportsFocusOnly() throws {
        let fixture = try makeFixture()
        let dispatcher = FocusNotificationDispatcher(controller: fixture.controller)
        XCTAssertTrue(fixture.controller.workspaceManager.setActiveWorkspace(fixture.ws2, on: fixture.monitor.id))
        dispatcher.notifyFocusChangesIfNeeded()

        XCTAssertTrue(fixture.controller.workspaceManager.clearNativeFocusOwner())

        XCTAssertEqual(
            dispatcher.notifyFocusChangesIfNeeded(),
            .init(focusChanged: true, workspaceChanged: false, monitorChanged: false)
        )
    }

    func testActiveWorkspaceSubscriptionReceivesEmptyTargetOnSwitch() async throws {
        let fixture = try makeFixture()
        let bridge = makeBridge(controller: fixture.controller)
        fixture.controller.ipcApplicationBridge = bridge
        let stream = await bridge.stream(for: .activeWorkspace)
        var iterator = stream.makeAsyncIterator()
        let publishingChanges = Mutex(0)
        let observers = [Notification.Name.omniwmFocusedWorkspaceChanged, .omniwmFocusedMonitorChanged].map { name in
            NotificationCenter.default.addObserver(forName: name, object: fixture.controller, queue: nil) { _ in
                publishingChanges.withLock { $0 += 1 }
            }
        }
        defer { observers.forEach(NotificationCenter.default.removeObserver) }

        fixture.controller.workspaceNavigationHandler.switchWorkspaceRelative(isNext: true)

        let event = try await nextEvent(in: stream)
        XCTAssertEqual(event.channel, .activeWorkspace)
        guard case let .activeWorkspace(result) = event.result.payload else {
            return XCTFail("unexpected payload \(event.result.payload)")
        }
        XCTAssertEqual(result.workspace?.rawName, "2")
        XCTAssertNil(result.focusedApp)
        XCTAssertNotNil(result.display)

        await WindowAdmissionTestSupport.drainLayoutRefreshes(fixture.controller)
        XCTAssertEqual(publishingChanges.withLock { $0 }, 1)
        XCTAssertEqual(fixture.controller.workspaceManager.nativeFocusOwner, .none)
        await bridge.shutdown()
        let trailing = await iterator.next()
        XCTAssertNil(trailing)
    }

    func testAdoptedMonitorChangesPublishDisplaySnapshots() async throws {
        let fixture = try makeFixture()
        let bridge = makeBridge(controller: fixture.controller)
        fixture.controller.ipcApplicationBridge = bridge
        let stream = await bridge.stream(for: .displayChanged)
        var iterator = stream.makeAsyncIterator()
        let lifecycle = fixture.controller.serviceLifecycleManager
        let second = makeMonitor(displayId: 2, name: "Second", width: 1440)

        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(
            currentMonitors: [fixture.monitor, second],
            performPostUpdateActions: false
        )
        let addedEvent = try await nextEvent(in: stream)
        let added = try displays(in: addedEvent)
        XCTAssertEqual(added.map(\.name), ["Events", "Second"])

        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(
            currentMonitors: [fixture.monitor, makeMonitor(displayId: 2, name: "Second", width: 1920)],
            performPostUpdateActions: false
        )
        let reconfiguredEvent = try await nextEvent(in: stream)
        let reconfigured = try displays(in: reconfiguredEvent)
        XCTAssertEqual(reconfigured.map(\.name), ["Events", "Second"])
        XCTAssertNotEqual(reconfigured[1].frame, added[1].frame)

        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(
            currentMonitors: [fixture.monitor],
            performPostUpdateActions: false
        )
        let removedEvent = try await nextEvent(in: stream)
        let removed = try displays(in: removedEvent)
        XCTAssertEqual(removed.map(\.name), ["Events"])

        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(
            currentMonitors: [fixture.monitor],
            performPostUpdateActions: false
        )
        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(
            currentMonitors: [fixture.monitor, makeMonitor(displayId: 3, name: "Transient", width: 1)],
            performPostUpdateActions: false
        )
        await bridge.publishEvent(.displayChanged)
        await bridge.shutdown()
        let trailing = await iterator.next()
        XCTAssertNil(trailing)
    }

    func testIdenticalDisplaySnapshotsAreNotRepublished() async throws {
        let fixture = try makeFixture()
        let bridge = makeBridge(controller: fixture.controller)
        let stream = await bridge.stream(for: .displayChanged)
        var iterator = stream.makeAsyncIterator()

        await bridge.publishEvent(.displayChanged)
        let first = try await nextEvent(in: stream)
        XCTAssertEqual(first.channel, .displayChanged)

        await bridge.publishEvent(.displayChanged)
        await bridge.shutdown()
        let trailing = await iterator.next()
        XCTAssertNil(trailing)
    }

    func testDisplayChangedPublishesAfterZeroSubscriberRoundTrip() async throws {
        let fixture = try makeFixture()
        let bridge = makeBridge(controller: fixture.controller)
        let lifecycle = fixture.controller.serviceLifecycleManager
        let second = makeMonitor(displayId: 2, name: "Second", width: 1440)

        let firstRegistration = await bridge.registerStream(for: .displayChanged)
        await bridge.publishEvent(.displayChanged)
        let firstSnapshot = try displays(in: try await nextEvent(in: firstRegistration.stream))
        XCTAssertEqual(firstSnapshot.map(\.name), ["Events"])

        await bridge.unregisterStream(firstRegistration)
        XCTAssertFalse(bridge.hasSubscribers(for: .displayChanged))

        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(
            currentMonitors: [fixture.monitor, second],
            performPostUpdateActions: false
        )
        await bridge.publishEvent(.displayChanged)

        let secondRegistration = await bridge.registerStream(for: .displayChanged)
        let initialEvents = await bridge.initialEvents(for: [.displayChanged])
        XCTAssertEqual(initialEvents.count, 1)
        let initialDisplays = try displays(in: initialEvents.first)
        XCTAssertEqual(initialDisplays.map(\.name), ["Events", "Second"])

        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(
            currentMonitors: [fixture.monitor],
            performPostUpdateActions: false
        )
        await bridge.publishEvent(.displayChanged)
        let returnedEvent = try await nextEvent(in: secondRegistration.stream)
        let returnedDisplays = try displays(in: returnedEvent)
        XCTAssertEqual(returnedDisplays.map(\.name), ["Events"])

        await bridge.unregisterStream(secondRegistration)
        await bridge.shutdown()
    }

    func testDisplayChangedPublishesAfterConnectionStopWithoutExplicitUnregister() async throws {
        let fixture = try makeFixture()
        let bridge = makeBridge(controller: fixture.controller)
        let lifecycle = fixture.controller.serviceLifecycleManager
        let second = makeMonitor(displayId: 2, name: "Second", width: 1440)

        var descriptors = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else {
            return XCTFail("socketpair failed: \(errno)")
        }
        let serverHandle = FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: true)
        let peerHandle = FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: true)
        defer { try? peerHandle.close() }

        let connection = IPCConnection(
            handle: serverHandle,
            bridge: bridge,
            onClose: { _ in }
        )
        addTeardownBlock { await connection.stop() }
        await connection.start()
        let subscribeLine = try IPCWire.encodeRequestLine(
            IPCRequest(
                id: "sub-1",
                subscribe: IPCSubscribeRequest(channels: [.displayChanged], sendInitial: true),
                authorizationToken: "token"
            )
        )
        await connection.process(subscribeLine)
        XCTAssertTrue(bridge.hasSubscribers(for: .displayChanged))

        await connection.stop()
        XCTAssertFalse(bridge.hasSubscribers(for: .displayChanged))

        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(
            currentMonitors: [fixture.monitor, second],
            performPostUpdateActions: false
        )

        let reconnected = await bridge.registerStream(for: .displayChanged)
        let initialEvents = await bridge.initialEvents(for: [.displayChanged])
        let initialDisplays = try displays(in: initialEvents.first)
        XCTAssertEqual(initialDisplays.map(\.name), ["Events", "Second"])

        lifecycle.monitorConfiguration.applyMonitorConfigurationChanged(
            currentMonitors: [fixture.monitor],
            performPostUpdateActions: false
        )
        await bridge.publishEvent(.displayChanged)
        let returnedDisplays = try displays(in: try await nextEvent(in: reconnected.stream))
        XCTAssertEqual(returnedDisplays.map(\.name), ["Events"])

        await bridge.unregisterStream(reconnected)
        await bridge.shutdown()
    }

    func testDisplayChangedSecondSubscriberInitialSnapshotInvalidatesDriftedBaseline() async throws {
        let fixture = try makeFixture()
        let bridge = makeBridge(controller: fixture.controller)

        let firstRegistration = await bridge.registerStream(for: .displayChanged)
        let firstInitial = await bridge.initialEvents(for: [.displayChanged])
        let firstDisplays = try displays(in: firstInitial.first)
        XCTAssertEqual(firstDisplays.map { $0.activeWorkspace?.rawName }, ["1"])

        XCTAssertTrue(fixture.controller.workspaceManager.setActiveWorkspace(fixture.ws2, on: fixture.monitor.id))

        let secondRegistration = await bridge.registerStream(for: .displayChanged)
        let secondInitial = await bridge.initialEvents(for: [.displayChanged])
        let secondDisplays = try displays(in: secondInitial.first)
        XCTAssertEqual(secondDisplays.map { $0.activeWorkspace?.rawName }, ["2"])

        XCTAssertTrue(fixture.controller.workspaceManager.setActiveWorkspace(fixture.ws1, on: fixture.monitor.id))
        await bridge.publishEvent(.displayChanged)

        let convergedSecond = try displays(in: try await nextEvent(in: secondRegistration.stream))
        XCTAssertEqual(convergedSecond.map { $0.activeWorkspace?.rawName }, ["1"])

        await bridge.unregisterStream(firstRegistration)
        await bridge.unregisterStream(secondRegistration)
        await bridge.shutdown()
    }

    @MainActor
    func testSecondSubscriberInitialSnapshotDoesNotSuppressLiveBroadcast() async throws {
        let fixture = try makeFixture()
        let bridge = makeBridge(controller: fixture.controller)

        let firstRegistration = await bridge.registerStream(for: .displayChanged)
        let firstInitial = await bridge.initialEvents(for: [.displayChanged])
        let firstDisplays = try displays(in: firstInitial.first)
        XCTAssertEqual(firstDisplays.map { $0.activeWorkspace?.rawName }, ["1"])

        XCTAssertTrue(fixture.controller.workspaceManager.setActiveWorkspace(fixture.ws2, on: fixture.monitor.id))

        let secondRegistration = await bridge.registerStream(for: .displayChanged)
        let secondInitial = await bridge.initialEvents(for: [.displayChanged])
        let secondDisplays = try displays(in: secondInitial.first)
        XCTAssertEqual(secondDisplays.map { $0.activeWorkspace?.rawName }, ["2"])

        // Publishing the displayChanged event for ws2 must still reach the first subscriber
        // even though the second subscriber's initial snapshot observed ws2 first.
        await bridge.publishEvent(.displayChanged)
        let deliveredToFirst = try displays(in: try await nextEvent(in: firstRegistration.stream))
        XCTAssertEqual(deliveredToFirst.map { $0.activeWorkspace?.rawName }, ["2"])

        await bridge.unregisterStream(firstRegistration)
        await bridge.unregisterStream(secondRegistration)
        await bridge.shutdown()
    }

    private func nextEvent(in stream: AsyncStream<IPCEventEnvelope>) async throws -> IPCEventEnvelope {
        let received = expectation(description: "IPC envelope received")
        var delivered: IPCEventEnvelope?
        let consumer = Task { @MainActor in
            var iterator = stream.makeAsyncIterator()
            delivered = await iterator.next()
            received.fulfill()
        }
        defer { consumer.cancel() }
        await fulfillment(of: [received], timeout: failureBound)
        return try XCTUnwrap(delivered, "Expected an IPC envelope before the deadline")
    }

    private func displays(in delivered: IPCEventEnvelope?) throws -> [IPCDisplayQuerySnapshot] {
        let event = try XCTUnwrap(delivered)
        XCTAssertEqual(event.channel, .displayChanged)
        guard case let .displays(result) = event.result.payload else {
            XCTFail("unexpected payload \(event.result.payload)")
            return []
        }
        return result.displays
    }

    private func makeMonitor(displayId: CGDirectDisplayID, name: String, width: CGFloat) -> Monitor {
        let frame = CGRect(x: 1600, y: 0, width: width, height: 900)
        return Monitor(
            id: .init(displayId: displayId),
            displayId: displayId,
            frame: frame,
            visibleFrame: frame,
            hasNotch: false,
            name: name
        )
    }

    private func makeBridge(controller: WMController) -> IPCApplicationBridge {
        let bridge = IPCApplicationBridge(
            controller: controller,
            appVersion: "0.0.0-test",
            sessionToken: "session",
            authorizationToken: "token"
        )
        addTeardownBlock { await bridge.shutdown() }
        return bridge
    }

    private func makeFixture() throws -> Fixture {
        let controller = WindowAdmissionTestSupport.controller(prefix: "IPCSessionEventPublicationTests")
        controller.layoutRefreshController.displayLinkActivationForTests = { _ in true }
        controller.settings.animationsEnabled = false
        controller.enableNiriLayout()
        let frame = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let monitor = Monitor(
            id: .init(displayId: 1),
            displayId: 1,
            frame: frame,
            visibleFrame: frame,
            hasNotch: false,
            name: "Events"
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        let ws1 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "1", createIfMissing: true))
        let ws2 = try XCTUnwrap(controller.workspaceManager.workspaceId(for: "2", createIfMissing: true))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(ws1, on: monitor.id))

        let token = WindowToken(pid: 7_301, windowId: 7_401)
        _ = controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: token),
            pid: token.pid,
            windowId: token.windowId,
            to: ws1
        )
        XCTAssertTrue(controller.workspaceManager.confirmManagedFocus(
            token,
            in: ws1,
            activateWorkspaceOnMonitor: false
        ))
        return Fixture(controller: controller, monitor: monitor, ws1: ws1, ws2: ws2, token: token)
    }
}
