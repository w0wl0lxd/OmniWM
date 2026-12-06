// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
@testable import OmniWM
import OmniWMIPC
import XCTest

@MainActor
final class IPCEnvironmentChannelTests: XCTestCase {
    func testProtocolVersionCoversTheEnvironmentChannels() {
        XCTAssertEqual(OmniWMIPCProtocol.version, 25)
    }

    func testManifestDescribesEveryEnvironmentChannelAndQuery() {
        for topic in IPCEnvironmentTopic.allCases {
            let channel = IPCSubscriptionChannel.allCases.first { $0.environmentTopic == topic }
            let query = IPCQueryName.allCases.first { $0.environmentTopic == topic }
            XCTAssertEqual(channel?.rawValue, topic.rawValue)
            XCTAssertEqual(query?.rawValue, topic.rawValue)
            let descriptor = IPCAutomationManifest.subscriptionDescriptors
                .first { $0.channel.environmentTopic == topic }
            XCTAssertEqual(descriptor?.resultKind, .environment)
            XCTAssertNotNil(IPCAutomationManifest.queryDescriptor(for: query ?? .overview))
        }
    }

    func testEnvironmentEventMatchesTheReferenceEncoderAndRoundTrips() throws {
        let results: [IPCEnvironmentResult] = [
            IPCEnvironmentResult(overviewOpen: true),
            IPCEnvironmentResult(overviewOpen: false),
            IPCEnvironmentResult(screenLocked: true),
            IPCEnvironmentResult(screenLocked: false),
            IPCEnvironmentResult(dark: true),
            IPCEnvironmentResult(dark: false)
        ]
        for result in results {
            let event = IPCEventEnvelope.success(
                id: "environment",
                channel: result.topic.channel,
                result: IPCResult(environment: result)
            )
            let line = try IPCWire.encodeEventLine(event)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            var reference = try encoder.encode(event)
            reference.append(0x0A)
            XCTAssertEqual(String(decoding: line, as: UTF8.self), String(decoding: reference, as: UTF8.self))
            XCTAssertEqual(try IPCWire.decodeEvent(from: line), event)
        }
    }

    func testQueryRouterReportsSessionAndOverviewState() throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "IPCEnvironmentChannelTests")
        let router = IPCQueryRouter(controller: controller, appVersion: "0.0.0-test", sessionToken: "session")

        XCTAssertEqual(router.environmentResult(.overview), IPCEnvironmentResult(overviewOpen: false))
        XCTAssertEqual(router.environmentResult(.session), IPCEnvironmentResult(screenLocked: false))
        controller.isLockScreenActive = true
        XCTAssertEqual(router.environmentResult(.session), IPCEnvironmentResult(screenLocked: true))
        XCTAssertEqual(router.environmentResult(.appearance).topic, .appearance)

        let result = IPCResult(query: IPCQueryRequest(name: .session), queryRouter: router)
        XCTAssertEqual(result, IPCResult(environment: IPCEnvironmentResult(screenLocked: true)))
    }

    func testSessionChannelPublishesLockAndUnlockTransitions() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "IPCEnvironmentChannelTests")
        let bridge = IPCApplicationBridge(
            controller: controller,
            appVersion: "0.0.0-test",
            sessionToken: "session",
            authorizationToken: "token"
        )
        addTeardownBlock { await bridge.shutdown() }
        controller.ipcApplicationBridge = bridge
        let registration = await bridge.registerStream(for: .session)
        var iterator = registration.stream.makeAsyncIterator()

        controller.isLockScreenActive = true
        let locked = await iterator.next()
        XCTAssertEqual(locked?.result, IPCResult(environment: IPCEnvironmentResult(screenLocked: true)))

        controller.isLockScreenActive = false
        let unlocked = await iterator.next()
        XCTAssertEqual(unlocked?.result, IPCResult(environment: IPCEnvironmentResult(screenLocked: false)))
        XCTAssertEqual(unlocked?.channel, .session)
    }

    private func makeBridge(_ controller: WMController) -> IPCApplicationBridge {
        let bridge = IPCApplicationBridge(
            controller: controller,
            appVersion: "0.0.0-test",
            sessionToken: "session",
            authorizationToken: "token"
        )
        addTeardownBlock { await bridge.shutdown() }
        controller.ipcApplicationBridge = bridge
        return bridge
    }

    func testOverviewVisibilityChangeEmitsAnOverviewEvent() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "IPCEnvironmentChannelTests")
        let bridge = makeBridge(controller)
        let registration = await bridge.registerStream(for: .overview)
        var iterator = registration.stream.makeAsyncIterator()

        controller.windowActionHandler.overviewVisibilityDidChange()
        let event = await iterator.next()

        XCTAssertEqual(event?.channel, .overview)
        XCTAssertEqual(event?.result, IPCResult(environment: IPCEnvironmentResult(overviewOpen: false)))
    }

    func testAppearanceChangeEmitsAnAppearanceEvent() async throws {
        let controller = WindowAdmissionTestSupport.controller(prefix: "IPCEnvironmentChannelTests")
        let bridge = makeBridge(controller)
        let registration = await bridge.registerStream(for: .appearance)
        var iterator = registration.stream.makeAsyncIterator()

        controller.effectiveAppearanceDidChange()
        let event = await iterator.next()

        let expected = IPCEnvironmentResult(dark: ShellAppearance.of(NSApplication.shared.effectiveAppearance).dark)
        XCTAssertEqual(event?.channel, .appearance)
        XCTAssertEqual(event?.result, IPCResult(environment: expected))
    }
}

private extension IPCEnvironmentTopic {
    var channel: IPCSubscriptionChannel {
        switch self {
        case .overview: .overview
        case .session: .session
        case .appearance: .appearance
        }
    }
}
