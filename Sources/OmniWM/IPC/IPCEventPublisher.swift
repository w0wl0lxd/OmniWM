// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

// Serial publish queue for IPC channels. Controller code enqueues a channel name synchronously on the main
// actor, so the order of enqueues is the order of snapshots. One loop builds each snapshot, drops it when it
// equals the last payload that this audience received, and yields the rest to the broker.
actor IPCEventPublisher {
    typealias Snapshot = @MainActor @Sendable (IPCSubscriptionChannel, UUID) -> IPCResult?

    struct Statistics: Equatable, Sendable {
        var snapshotsBuilt = 0
        var eventsYielded = 0
        var duplicatesSkipped: Int {
            snapshotsBuilt - eventsYielded
        }
    }

    private struct Request: Sendable {
        let channel: IPCSubscriptionChannel
        let completion: CheckedContinuation<Void, Never>?
    }

    private struct CachedPayload {
        let epoch: Int
        let result: IPCResult
    }

    private let broker: IPCEventBroker
    private let snapshot: Snapshot
    private let queue: AsyncStream<Request>.Continuation
    private var cache: [IPCSubscriptionChannel: CachedPayload] = [:]
    private(set) var statistics = Statistics()

    init(broker: IPCEventBroker, snapshot: @escaping Snapshot) {
        self.broker = broker
        self.snapshot = snapshot
        let (stream, continuation) = AsyncStream.makeStream(of: Request.self, bufferingPolicy: .unbounded)
        queue = continuation
        Task(priority: .userInitiated) { [weak self] in
            for await request in stream {
                guard let self else {
                    request.completion?.resume()
                    continue
                }
                await self.process(request)
            }
        }
    }

    deinit {
        queue.finish()
    }

    // Fire and forget. Safe to call from any context; requests run in the order of the calls.
    nonisolated func enqueue(_ channel: IPCSubscriptionChannel) {
        guard broker.hasSubscribers(for: channel) else { return }
        queue.yield(Request(channel: channel, completion: nil))
    }

    // Returns after this request, and every request enqueued before it, has been processed.
    func publish(_ channel: IPCSubscriptionChannel) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let result = queue.yield(Request(channel: channel, completion: continuation))
            if case .terminated = result {
                continuation.resume()
            }
        }
    }

    func shutdown() {
        queue.finish()
        cache.removeAll()
    }

    private func process(_ request: Request) async {
        defer { request.completion?.resume() }
        let channel = request.channel
        guard broker.hasSubscribers(for: channel) else {
            cache[channel] = nil
            return
        }
        let epoch = broker.subscriptionEpoch(for: channel)
        let eventId = UUID()
        guard let result = await snapshot(channel, eventId) else { return }
        statistics.snapshotsBuilt += 1
        if let cached = cache[channel], cached.epoch == epoch, cached.result == result {
            return
        }
        cache[channel] = CachedPayload(epoch: epoch, result: result)
        statistics.eventsYielded += 1
        await broker.publish(IPCEventEnvelope.success(id: eventId.uuidString, channel: channel, result: result))
    }
}
