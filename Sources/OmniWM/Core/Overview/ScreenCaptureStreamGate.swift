// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

// replayd shows one acknowledgement alert for each start it still holds when the client exits,
// so starts in flight stay bounded and quit drains them.
@MainActor
final class ScreenCaptureStreamGate {
    static let shared = ScreenCaptureStreamGate()

    let maximumStartsInFlight: Int
    private(set) var isClosed = false
    private(set) var pendingCalls = 0
    private var startsInFlight = 0
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var idleWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var runningStops: [ObjectIdentifier: @MainActor () -> Void] = [:]

    init(maximumStartsInFlight: Int = 4) {
        self.maximumStartsInFlight = max(1, maximumStartsInFlight)
    }

    var runningCount: Int {
        runningStops.count
    }

    func start(_ start: @MainActor () async throws -> Void) async throws {
        if startsInFlight >= maximumStartsInFlight {
            await withCheckedContinuation { startWaiters.append($0) }
        } else {
            startsInFlight += 1
        }
        defer { releaseStartSlot() }
        guard !isClosed else { throw CancellationError() }
        try Task.checkCancellation()
        beginCall()
        defer { endCall() }
        try await start()
    }

    func register(_ stream: AnyObject, stop: @escaping @MainActor () -> Void) {
        runningStops[ObjectIdentifier(stream)] = stop
    }

    func unregister(_ stream: AnyObject) {
        runningStops.removeValue(forKey: ObjectIdentifier(stream))
    }

    func beginCall() {
        pendingCalls += 1
    }

    func endCall() {
        pendingCalls = max(0, pendingCalls - 1)
        guard pendingCalls == 0 else { return }
        let waiters = Array(idleWaiters.values)
        idleWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        let stops = Array(runningStops.values)
        runningStops.removeAll()
        for stop in stops { stop() }
    }

    func closeAndDrain(timeout: Duration) async {
        close()
        guard pendingCalls > 0 else { return }
        let id = UUID()
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            self?.idleWaiters.removeValue(forKey: id)?.resume()
        }
        await withCheckedContinuation { idleWaiters[id] = $0 }
        timer.cancel()
    }

    private func releaseStartSlot() {
        if startWaiters.isEmpty {
            startsInFlight -= 1
        } else {
            startWaiters.removeFirst().resume()
        }
    }
}
