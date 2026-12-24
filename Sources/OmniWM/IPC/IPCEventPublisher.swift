// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import OmniWMIPC

// Serial publish queue for IPC channels. Controller code enqueues a channel name synchronously on the main
// actor, so the order of enqueues is the order of snapshots. One loop builds each snapshot, drops it when it
// equals the last payload that this audience received, and yields the rest to the broker. Initial snapshots
// for new subscribers run in the same loop, so they are ordered with the broadcasts around them.
actor IPCEventPublisher {
    typealias Snapshot = @MainActor @Sendable (IPCSubscriptionChannel, UUID) -> IPCResult?

    struct Statistics: Equatable, Sendable {
        var snapshotsBuilt = 0
        var eventsYielded = 0
        var duplicatesSkipped: Int {
            snapshotsBuilt - eventsYielded
        }
    }

    private enum Request: Sendable {
        case broadcast(IPCSubscriptionChannel, completion: CheckedContinuation<Void, Never>?)
        case initial(IPCSubscriptionChannel, completion: CheckedContinuation<IPCEventEnvelope?, Never>)

        func abandon() {
            switch self {
            case let .broadcast(_, completion):
                completion?.resume()
            case let .initial(_, completion):
                completion.resume(returning: nil)
            }
        }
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
                    request.abandon()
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
        queue.yield(.broadcast(channel, completion: nil))
    }

    // Returns after this request, and every request enqueued before it, has been processed.
    func publish(_ channel: IPCSubscriptionChannel) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let result = queue.yield(.broadcast(channel, completion: continuation))
            if case .terminated = result {
                continuation.resume()
            }
        }
    }

    // Builds the snapshot that only one new subscriber receives. Returns nil after shutdown.
    func initialEvent(for channel: IPCSubscriptionChannel) async -> IPCEventEnvelope? {
        await withCheckedContinuation { (continuation: CheckedContinuation<IPCEventEnvelope?, Never>) in
            let result = queue.yield(.initial(channel, completion: continuation))
            if case .terminated = result {
                continuation.resume(returning: nil)
            }
        }
    }

    func shutdown() {
        queue.finish()
        cache.removeAll()
    }

    private func process(_ request: Request) async {
        switch request {
        case let .broadcast(channel, completion):
            await broadcast(channel)
            completion?.resume()
        case let .initial(channel, completion):
            completion.resume(returning: await buildInitialEvent(for: channel))
        }
    }

    // The payload goes to one subscriber, so it must not become the cached broadcast: the others still need
    // it. When it differs from the cache, the audience no longer agrees on one last payload, so the cache is
    // dropped and the next broadcast reaches everyone, even if it equals the previous broadcast.
    private func buildInitialEvent(for channel: IPCSubscriptionChannel) async -> IPCEventEnvelope? {
        let eventId = UUID()
        guard let result = await snapshot(channel, eventId) else { return nil }
        if let cached = cache[channel], cached.result != result {
            cache[channel] = nil
        }
        return IPCEventEnvelope.success(id: eventId.uuidString, channel: channel, result: result)
    }

    private func broadcast(_ channel: IPCSubscriptionChannel) async {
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
