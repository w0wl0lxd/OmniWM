// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

private final class BodyRunCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

final class RunLoopJobCancellationTests: XCTestCase {
    private var thread: Thread!

    override func setUp() {
        super.setUp()
        let thread = Thread {
            let port = NSMachPort()
            RunLoop.current.add(port, forMode: .default)
            CFRunLoopRun()
        }
        thread.name = "OmniWM-RunLoopJobTests"
        thread.start()
        self.thread = thread
    }

    override func tearDown() {
        thread.runInLoopAsync { _ in
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        thread = nil
        super.tearDown()
    }

    private func waitForMarker() {
        let marker = expectation(description: "marker job ran")
        thread.runInLoopAsync { _ in
            marker.fulfill()
        }
        wait(for: [marker], timeout: failureBound)
    }

    func testCancelBeforeRunLoopProcessesJobSkipsBody() {
        let counter = BodyRunCounter()
        let gate = DispatchSemaphore(value: 0)
        thread.runInLoopAsync { _ in
            gate.wait()
        }

        let job = thread.runInLoopAsync { _ in
            counter.increment()
        }
        job.cancel()
        gate.signal()

        waitForMarker()
        XCTAssertEqual(counter.value, 0)
        XCTAssertTrue(job.isCancelled)
    }

    func testBodyRunsExactlyOnceWithoutCancellation() {
        let counter = BodyRunCounter()
        let bodyRan = expectation(description: "body ran")
        let job = thread.runInLoopAsync { _ in
            counter.increment()
            bodyRan.fulfill()
        }

        wait(for: [bodyRan], timeout: failureBound)
        waitForMarker()
        XCTAssertEqual(counter.value, 1)
        XCTAssertFalse(job.isCancelled)
    }

    func testPrecancelledJobSkipsBodyWhenAutoCheckingCancellation() {
        let counter = BodyRunCounter()
        let job = RunLoopJob()
        job.cancel()

        thread.runInLoopAsync(job: job) { _ in
            counter.increment()
        }

        waitForMarker()
        XCTAssertEqual(counter.value, 0)
    }

    func testPrecancelledJobStillRunsBodyWithoutAutoCheck() {
        let counter = BodyRunCounter()
        let bodyRan = expectation(description: "body ran despite cancellation")
        let job = RunLoopJob()
        job.cancel()

        thread.runInLoopAsync(job: job, autoCheckCancelled: false) { job in
            counter.increment()
            XCTAssertTrue(job.isCancelled)
            bodyRan.fulfill()
        }

        wait(for: [bodyRan], timeout: failureBound)
        XCTAssertEqual(counter.value, 1)
    }

    func testCancelIsIdempotentAndCheckCancellationThrows() throws {
        let job = RunLoopJob()
        XCTAssertFalse(job.isCancelled)
        XCTAssertNoThrow(try job.checkCancellation())

        job.schedule { _ in }

        job.cancel()
        job.cancel()

        XCTAssertNil(job.takeScheduledBody())
        XCTAssertTrue(job.isCancelled)
        XCTAssertThrowsError(try job.checkCancellation()) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testRunLoopResumeStateCancelsTimeoutTaskOnCancellationAndPostResumeInstall() async throws {
        let state = RunLoopResumeState<Int>()
        let cancelledImmediately = expectation(description: "timeout task cancelled on resume")
        let timeoutTask = Task.detached {
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                cancelledImmediately.fulfill()
            }
        }

        do {
            let _: Int = try await withCheckedThrowingContinuation { continuation in
                XCTAssertNil(state.install(continuation))
                state.installTimeoutTask(timeoutTask)
                if let taken = state.takeContinuation(orStore: .failure(CancellationError())) {
                    taken.resume(throwing: CancellationError())
                }
            }
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected.
        }
        await fulfillment(of: [cancelledImmediately], timeout: failureBound)

        let lateCancelled = expectation(description: "late-installed timeout task cancelled immediately")
        let lateTimeoutTask = Task.detached {
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                lateCancelled.fulfill()
            }
        }
        state.installTimeoutTask(lateTimeoutTask)
        await fulfillment(of: [lateCancelled], timeout: failureBound)
    }

    func testRunInLoopRejectsFinishedThreadImmediatelyWithoutStallingForTimeout() async throws {
        let finished = expectation(description: "worker thread exited")
        let exitedThread = Thread {
            finished.fulfill()
        }
        exitedThread.start()
        await fulfillment(of: [finished], timeout: failureBound)
        let deadline = Date().addingTimeInterval(failureBound)
        while !exitedThread.isFinished, Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(exitedThread.isFinished)

        let start = ContinuousClock.now
        do {
            let _: Int = try await exitedThread.runInLoop(timeout: .seconds(10)) { _ in 1 }
            XCTFail("Expected RunLoopUnavailableError on finished thread")
        } catch is RunLoopUnavailableError {
            // Expected.
        }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
    }
}
