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
    private var startWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    private var idleWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var running: [ObjectIdentifier: Registration] = [:]

    private struct Registration {
        weak var stream: AnyObject?
        let stop: @MainActor () -> Void
    }

    init(maximumStartsInFlight: Int = 6) {
        self.maximumStartsInFlight = max(1, maximumStartsInFlight)
    }

    var runningCount: Int {
        running.values.filter { $0.stream != nil }.count
    }

    func start(_ start: @MainActor () async throws -> Void) async throws {
        guard !isClosed else { throw CancellationError() }
        try Task.checkCancellation()
        let acquired = await acquireStartSlot()
        guard acquired else { throw CancellationError() }
        defer { releaseStartSlot() }
        guard !isClosed else { throw CancellationError() }
        try Task.checkCancellation()
        beginCall()
        defer { endCall() }
        try await start()
    }

    func register(_ stream: AnyObject, stop: @escaping @MainActor () -> Void) {
        running = running.filter { $0.value.stream != nil }
        running[ObjectIdentifier(stream)] = Registration(stream: stream, stop: stop)
    }

    func unregister(_ stream: AnyObject) {
        running.removeValue(forKey: ObjectIdentifier(stream))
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
        let queued = startWaiters
        startWaiters.removeAll()
        for waiter in queued { waiter.continuation.resume(returning: false) }
        let stops = running.values.filter { $0.stream != nil }.map(\.stop)
        running.removeAll()
        for stop in stops { stop() }
    }

    func closeAndDrain(timeout: Duration) async {
        close()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while pendingCalls > 0, clock.now < deadline {
            let id = UUID()
            let timer = Task { @MainActor [weak self] in
                try? await Task.sleep(until: deadline, clock: clock)
                self?.idleWaiters.removeValue(forKey: id)?.resume()
            }
            await withCheckedContinuation { idleWaiters[id] = $0 }
            timer.cancel()
        }
    }

    private func acquireStartSlot() async -> Bool {
        if startsInFlight < maximumStartsInFlight {
            startsInFlight += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if isClosed || Task.isCancelled {
                    continuation.resume(returning: false)
                } else if startsInFlight < maximumStartsInFlight {
                    startsInFlight += 1
                    continuation.resume(returning: true)
                } else {
                    startWaiters.append((id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelStartWaiter(id: id)
            }
        }
    }

    private func cancelStartWaiter(id: UUID) {
        guard let index = startWaiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = startWaiters.remove(at: index)
        waiter.continuation.resume(returning: false)
    }

    private func releaseStartSlot() {
        if startWaiters.isEmpty {
            startsInFlight = max(0, startsInFlight - 1)
        } else {
            let waiter = startWaiters.removeFirst()
            waiter.continuation.resume(returning: true)
        }
    }
}
