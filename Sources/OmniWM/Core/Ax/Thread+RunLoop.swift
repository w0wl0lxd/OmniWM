// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct RunLoopTimeoutError: LocalizedError, Sendable {
    let timeout: Duration

    var errorDescription: String? {
        "Run loop operation timed out after \(timeout)."
    }
}

struct RunLoopUnavailableError: LocalizedError, Sendable {
    var errorDescription: String? {
        "Target run loop thread is no longer running."
    }
}

// Coordinates continuation installation and exactly-once resumption across
// run-loop execution, timeout, and task cancellation.
final class RunLoopResumeState<T: Sendable>: @unchecked Sendable {
    private enum State {
        case empty
        case waiting(CheckedContinuation<T, any Error>)
        case pending(Result<T, any Error>)
        case resumed
    }

    private let lock = NSLock()
    private var state: State = .empty
    private var timeoutTask: Task<Void, Never>?

    func install(_ continuation: CheckedContinuation<T, any Error>) -> Result<T, any Error>? {
        lock.lock()
        defer { lock.unlock() }

        switch state {
        case .empty:
            state = .waiting(continuation)
            return nil
        case let .pending(result):
            state = .resumed
            return result
        case .waiting,
             .resumed:
            return nil
        }
    }

    func installTimeoutTask(_ task: Task<Void, Never>) {
        let shouldCancelImmediately: Bool
        lock.lock()
        switch state {
        case .waiting:
            timeoutTask = task
            shouldCancelImmediately = false
        case .empty,
             .pending,
             .resumed:
            shouldCancelImmediately = true
        }
        lock.unlock()
        if shouldCancelImmediately {
            task.cancel()
        }
    }

    func takeContinuation(orStore result: Result<T, any Error>) -> CheckedContinuation<T, any Error>? {
        let taskToCancel: Task<Void, Never>?
        let continuation: CheckedContinuation<T, any Error>?

        lock.lock()
        switch state {
        case .empty:
            state = .pending(result)
            taskToCancel = timeoutTask
            timeoutTask = nil
            continuation = nil
        case let .waiting(waitingContinuation):
            state = .resumed
            taskToCancel = timeoutTask
            timeoutTask = nil
            continuation = waitingContinuation
        case .pending,
             .resumed:
            taskToCancel = nil
            continuation = nil
        }
        lock.unlock()

        taskToCancel?.cancel()
        return continuation
    }
}

extension Thread {
    @discardableResult
    func runInLoopAsync(
        job: RunLoopJob = RunLoopJob(),
        autoCheckCancelled: Bool = true,
        _ body: @Sendable @escaping (RunLoopJob) -> Void
    ) -> RunLoopJob {
        job.schedule(body)
        let action = RunLoopAction(job: job, autoCheckCancelled: autoCheckCancelled)
        action.perform(#selector(action.action), on: self, with: nil, waitUntilDone: false)
        return job
    }

    nonisolated(nonsending) func runInLoop<T: Sendable>(
        timeout: Duration = .seconds(2),
        onUndeliveredSuccess: @Sendable @escaping (T) -> Void = { _ in },
        _ body: @Sendable @escaping (RunLoopJob) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        if isFinished { throw RunLoopUnavailableError() }
        let job = RunLoopJob()
        let state = RunLoopResumeState<T>()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                if let pendingResult = state.install(cont) {
                    cont.resume(with: pendingResult)
                    return
                }

                let timeoutTask = Task.detached(priority: Task.currentPriority) {
                    guard (try? await Task.sleep(for: timeout)) != nil else { return }
                    job.cancel()
                    let timeoutError = RunLoopTimeoutError(timeout: timeout)
                    state.takeContinuation(orStore: .failure(timeoutError))?.resume(throwing: timeoutError)
                }
                state.installTimeoutTask(timeoutTask)

                self.runInLoopAsync(job: job, autoCheckCancelled: false) { job in
                    do {
                        try job.checkCancellation()
                        let value = try body(job)
                        guard let continuation = state.takeContinuation(orStore: .success(value)) else {
                            onUndeliveredSuccess(value)
                            return
                        }
                        continuation.resume(returning: value)
                    } catch {
                        state.takeContinuation(orStore: .failure(error))?.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            job.cancel()
            let cancellationError = CancellationError()
            state.takeContinuation(orStore: .failure(cancellationError))?.resume(throwing: cancellationError)
        }
    }
}

final class RunLoopAction: NSObject, Sendable {
    private let job: RunLoopJob
    private let autoCheckCancelled: Bool

    init(job: RunLoopJob, autoCheckCancelled: Bool) {
        self.job = job
        self.autoCheckCancelled = autoCheckCancelled
    }

    @objc func action() {
        guard let body = job.takeScheduledBody() else { return }
        if autoCheckCancelled, job.isCancelled { return }
        body(job)
    }
}
