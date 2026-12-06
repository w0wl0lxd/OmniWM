// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import OmniWMIPC
import XCTest

@MainActor
final class IPCEventPublisherTests: XCTestCase {
    @MainActor
    private final class StateBox {
        var value = 0
    }

    private struct Harness {
        let broker: IPCEventBroker
        let publisher: IPCEventPublisher
        let box: StateBox
    }

    private var registrations: [IPCEventStreamRegistration] = []

    private func subscribe(
        _ harness: Harness,
        to channel: IPCSubscriptionChannel
    ) async -> IPCEventStreamRegistration {
        let registration = await harness.broker.registerStream(for: channel)
        registrations.append(registration)
        return registration
    }

    private func makeHarness() -> Harness {
        let broker = IPCEventBroker()
        let box = StateBox()
        let publisher = IPCEventPublisher(broker: broker) { [box] _ in
            IPCResult(pong: IPCPingResult(message: "\(box.value)"))
        }
        addTeardownBlock { await broker.finishAll() }
        return Harness(broker: broker, publisher: publisher, box: box)
    }

    private func collect(_ stream: AsyncStream<IPCEventEnvelope>) -> Task<[Int], Never> {
        Task { @MainActor in
            var seen: [Int] = []
            for await event in stream {
                if case let .pong(pong) = event.result.payload, let value = Int(pong.message) {
                    seen.append(value)
                }
            }
            return seen
        }
    }

    func testEqualPayloadPublishedTwiceYieldsOneEvent() async {
        let harness = makeHarness()
        _ = await subscribe(harness, to: .focus)

        harness.box.value = 1
        await harness.publisher.publish(.focus)
        await harness.publisher.publish(.focus)

        let statistics = await harness.publisher.statistics
        XCTAssertEqual(statistics.snapshotsBuilt, 2)
        XCTAssertEqual(statistics.eventsYielded, 1)
        XCTAssertEqual(statistics.duplicatesSkipped, 1)
    }

    func testChangeAfterDuplicateYieldsSecondEvent() async {
        let harness = makeHarness()
        _ = await subscribe(harness, to: .focus)

        harness.box.value = 1
        await harness.publisher.publish(.focus)
        await harness.publisher.publish(.focus)
        harness.box.value = 2
        await harness.publisher.publish(.focus)

        let statistics = await harness.publisher.statistics
        XCTAssertEqual(statistics.snapshotsBuilt, 3)
        XCTAssertEqual(statistics.eventsYielded, 2)
    }

    func testQueuedPublishesBuildASnapshotEachButYieldTheFinalStateOnce() async {
        let harness = makeHarness()
        _ = await subscribe(harness, to: .focus)
        let recordedSequence = [1, 1, 2, 2, 2, 3, 1, 1]

        for state in recordedSequence {
            harness.box.value = state
            harness.publisher.enqueue(.focus)
        }
        await harness.publisher.publish(.focus)

        let statistics = await harness.publisher.statistics
        XCTAssertEqual(statistics.snapshotsBuilt, recordedSequence.count + 1)
        XCTAssertEqual(statistics.eventsYielded, 1)
    }

    func testReplayWithInterleavedPublishesYieldsOneEventPerChange() async {
        let harness = makeHarness()
        _ = await subscribe(harness, to: .focus)
        let recordedSequence = [1, 1, 2, 2, 2, 3, 1, 1]

        for state in recordedSequence {
            harness.box.value = state
            await harness.publisher.publish(.focus)
        }

        let statistics = await harness.publisher.statistics
        XCTAssertEqual(statistics.snapshotsBuilt, recordedSequence.count)
        XCTAssertEqual(statistics.eventsYielded, 4)
    }

    func testNewSubscriberAfterTheLastOneLeftSeesTheNextEqualPayload() async {
        let harness = makeHarness()
        let first = await subscribe(harness, to: .focus)
        harness.box.value = 1
        await harness.publisher.publish(.focus)
        await harness.broker.removeStream(id: first.id, from: .focus)

        _ = await subscribe(harness, to: .focus)
        await harness.publisher.publish(.focus)

        let statistics = await harness.publisher.statistics
        XCTAssertEqual(statistics.eventsYielded, 2)
    }

    func testChannelsKeepSeparatePayloadCaches() async {
        let harness = makeHarness()
        _ = await subscribe(harness, to: .focus)
        _ = await subscribe(harness, to: .windowsChanged)

        harness.box.value = 1
        await harness.publisher.publish(.focus)
        await harness.publisher.publish(.windowsChanged)

        let statistics = await harness.publisher.statistics
        XCTAssertEqual(statistics.eventsYielded, 2)
    }

    func testEnqueueWithoutSubscribersBuildsNoSnapshot() async {
        let harness = makeHarness()

        harness.publisher.enqueue(.focus)
        await harness.publisher.publish(.focus)

        let statistics = await harness.publisher.statistics
        XCTAssertEqual(statistics, IPCEventPublisher.Statistics())
    }

    func testThousandOrderedPublishesDeliverTheFinalStateInOrder() async {
        let harness = makeHarness()
        let registration = await subscribe(harness, to: .focus)
        let collector = collect(registration.stream)
        let publishCount = 1000

        for value in 1 ... publishCount {
            harness.box.value = value
            harness.publisher.enqueue(.focus)
            if value.isMultiple(of: 7) {
                await Task.yield()
            }
        }
        await harness.publisher.publish(.focus)
        await harness.broker.finishAll()
        let seen = await collector.value

        XCTAssertEqual(seen.last, publishCount)
        XCTAssertEqual(seen, seen.sorted())
        XCTAssertEqual(Set(seen).count, seen.count)
        let statistics = await harness.publisher.statistics
        XCTAssertEqual(statistics.snapshotsBuilt, publishCount + 1)
        XCTAssertGreaterThanOrEqual(statistics.eventsYielded, seen.count)
    }

    func testShutdownReleasesPendingPublishCalls() async {
        let harness = makeHarness()
        _ = await subscribe(harness, to: .focus)

        await harness.publisher.shutdown()
        await harness.publisher.publish(.focus)

        let statistics = await harness.publisher.statistics
        XCTAssertEqual(statistics.snapshotsBuilt, 0)
    }
}
