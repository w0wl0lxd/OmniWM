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
        // Each snapshot consumes the next scripted value when it runs, not when the call is queued.
        var script: [Int] = []
        var processedChannels: [IPCSubscriptionChannel] = []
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
        let publisher = IPCEventPublisher(broker: broker) { [box] channel, _ in
            box.processedChannels.append(channel)
            if !box.script.isEmpty {
                box.value = box.script.removeFirst()
            }
            return IPCResult(pong: IPCPingResult(message: "\(box.value)"))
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
        let scriptedSequence = [1, 1, 2, 2, 2, 3, 1, 1]
        harness.box.script = scriptedSequence + [1]

        for _ in scriptedSequence {
            harness.publisher.enqueue(.focus)
        }
        await harness.publisher.publish(.focus)

        let statistics = await harness.publisher.statistics
        XCTAssertEqual(statistics.snapshotsBuilt, scriptedSequence.count + 1)
        XCTAssertEqual(statistics.eventsYielded, 4)
        XCTAssertEqual(harness.box.value, 1)
    }

    func testQueuedRequestsAreProcessedInEnqueueOrder() async {
        let harness = makeHarness()
        let channels: [IPCSubscriptionChannel] = [
            .layoutChanged, .focus, .windowsChanged, .displayChanged, .workspaceBar, .focusedMonitor, .activeWorkspace
        ]
        for channel in channels {
            _ = await subscribe(harness, to: channel)
        }

        for channel in channels {
            harness.publisher.enqueue(channel)
        }
        await harness.publisher.publish(.focus)

        XCTAssertEqual(harness.box.processedChannels, channels + [.focus])
    }

    func testScriptedSequenceWithInterleavedPublishesYieldsOneEventPerChange() async {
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

    func testThousandQueuedRequestsDeliverEveryScriptedChangeInOrder() async {
        let harness = makeHarness()
        let registration = await subscribe(harness, to: .focus)
        let collector = collect(registration.stream)
        let publishCount = 1000
        // Values go up and down, so a reordered or stale snapshot changes the delivered sequence.
        let script = (1 ... publishCount).map { ($0 * 7) % 5 }
        let fullScript = script + [script.last ?? 0]
        harness.box.script = fullScript

        for index in 0 ..< publishCount {
            harness.publisher.enqueue(.focus)
            if index.isMultiple(of: 7) {
                await Task.yield()
            }
        }
        await harness.publisher.publish(.focus)
        await harness.broker.finishAll()
        let seen = await collector.value

        var expected: [Int] = []
        for value in fullScript where expected.last != value {
            expected.append(value)
        }
        // The broker keeps only the newest event per subscriber, so a slow reader can miss changes.
        // What it does see must keep the scripted order, and the last one must match the final state.
        var cursor = expected.startIndex
        for value in seen {
            guard let hit = expected[cursor...].firstIndex(of: value) else {
                XCTFail("delivered value \(value) is out of scripted order")
                break
            }
            cursor = expected.index(after: hit)
        }
        XCTAssertEqual(seen.last, harness.box.value)
        let statistics = await harness.publisher.statistics
        XCTAssertEqual(statistics.snapshotsBuilt, publishCount + 1)
        XCTAssertEqual(statistics.eventsYielded, expected.count)
    }

    func testInitialEventInvalidatesTheCacheOnlyWhenItDiffers() async {
        let harness = makeHarness()
        _ = await subscribe(harness, to: .focus)
        harness.box.script = [1, 1, 1, 2, 1]

        await harness.publisher.publish(.focus)
        let equalInitial = await harness.publisher.initialEvent(for: .focus)
        await harness.publisher.publish(.focus)
        XCTAssertEqual(equalInitial?.result, IPCResult(pong: IPCPingResult(message: "1")))
        let deduplicated = await harness.publisher.statistics
        XCTAssertEqual(deduplicated.eventsYielded, 1)

        let driftedInitial = await harness.publisher.initialEvent(for: .focus)
        await harness.publisher.publish(.focus)
        XCTAssertEqual(driftedInitial?.result, IPCResult(pong: IPCPingResult(message: "2")))
        let afterDrift = await harness.publisher.statistics
        XCTAssertEqual(afterDrift.eventsYielded, 2)
    }

    func testInitialEventAfterShutdownReturnsNil() async {
        let harness = makeHarness()
        _ = await subscribe(harness, to: .focus)

        await harness.publisher.shutdown()
        let event = await harness.publisher.initialEvent(for: .focus)

        XCTAssertNil(event)
        XCTAssertTrue(harness.box.processedChannels.isEmpty)
    }

    func testShutdownReleasesPendingPublishCalls() async {
        let harness = makeHarness()
        _ = await subscribe(harness, to: .focus)

        await harness.publisher.shutdown()
        await harness.publisher.publish(.focus)

        let statistics = await harness.publisher.statistics
        XCTAssertEqual(statistics.snapshotsBuilt, 0)
    }

    func testRemoveStreamFinishesContinuation() async {
        let broker = IPCEventBroker()
        let registration = await broker.registerStream(for: .focus)
        XCTAssertTrue(broker.hasSubscribers(for: .focus))

        let finished = Task {
            var count = 0
            for await _ in registration.stream {
                count += 1
            }
            return count
        }

        await broker.removeStream(id: registration.id, from: .focus)
        let received = await finished.value
        XCTAssertEqual(received, 0)
        XCTAssertFalse(broker.hasSubscribers(for: .focus))
    }

    func testReleasedDemandIsNotCountedAgainWhenTheStreamIsRemoved() async {
        let broker = IPCEventBroker()
        let closing = await broker.registerStream(for: .focus)
        let remaining = await broker.registerStream(for: .focus)

        broker.releaseDemand(for: closing)
        await broker.removeStream(id: closing.id, from: .focus)
        XCTAssertTrue(broker.hasSubscribers(for: .focus))

        broker.releaseDemand(for: remaining)
        XCTAssertFalse(broker.hasSubscribers(for: .focus))
        await broker.finishAll()
    }

    func testRegisterStreamAfterFinishAllReturnsTerminatedStreamWithoutDemand() async {
        let broker = IPCEventBroker()
        let initialEpoch = broker.subscriptionEpoch(for: .focus)
        await broker.finishAll()

        let registration = await broker.registerStream(for: .focus)
        var received = 0
        for await _ in registration.stream {
            received += 1
        }

        XCTAssertEqual(received, 0)
        XCTAssertFalse(broker.hasSubscribers(for: .focus))
        XCTAssertEqual(broker.subscriptionEpoch(for: .focus), initialEpoch)
    }
}
