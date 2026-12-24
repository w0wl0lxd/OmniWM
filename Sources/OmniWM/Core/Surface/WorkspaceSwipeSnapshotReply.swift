// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

enum WorkspaceSwipeSnapshotOutcome<Value> {
    case value(Value)
    case failed((any Error)?)
    case timedOut
    case cancelled
}

final class WorkspaceSwipeSnapshotReply<Value>: @unchecked Sendable {
    typealias Outcome = WorkspaceSwipeSnapshotOutcome<Value>

    final class Completion: Sendable {
        private let reply: WorkspaceSwipeSnapshotReply<Value>

        fileprivate init(_ reply: WorkspaceSwipeSnapshotReply<Value>) {
            self.reply = reply
        }

        deinit {
            reply.finish(.failed(nil))
        }

        func callAsFunction(_ value: Value?, _ error: (any Error)?) {
            if let value {
                reply.finish(.value(value))
            } else {
                reply.finish(.failed(error))
            }
        }
    }

    private let lock = NSLock()
    private var result: Outcome?
    private var continuation: CheckedContinuation<Void, Never>?

    private var current: Outcome? {
        lock.withLock { result }
    }

    @MainActor
    static func outcome(until deadline: ContinuousClock.Instant, start: (Completion) -> Void) async -> Outcome {
        let reply = WorkspaceSwipeSnapshotReply()
        start(Completion(reply))
        let timeout = Task {
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
            } catch {
                return
            }
            reply.finish(.timedOut)
        }
        defer { timeout.cancel() }
        await withTaskCancellationHandler {
            await reply.wait()
        } onCancel: {
            reply.finish(.cancelled)
        }
        return reply.current ?? .failed(nil)
    }

    private func finish(_ outcome: Outcome) {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard result == nil else { return nil }
            result = outcome
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }

    private func wait() async {
        await withCheckedContinuation { waiting in
            let isFinished = lock.withLock {
                guard result == nil else { return true }
                continuation = waiting
                return false
            }
            if isFinished { waiting.resume() }
        }
    }
}
