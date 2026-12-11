// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import ScreenCaptureKit
import XCTest

@MainActor
final class OverviewPreviewStopErrorTests: XCTestCase {
    private struct SampleError: Error {}

    func testSuccessfulStopIsNotAFailure() {
        XCTAssertFalse(OverviewNativePreviewStream.isStopFailure(nil))
    }

    func testStoppingAStreamThatIsNotRunningIsNotAFailure() {
        let error = SCStreamError(.attemptToStopStreamState)

        XCTAssertEqual(error.code.rawValue, -3808)
        XCTAssertFalse(OverviewNativePreviewStream.isStopFailure(error))
    }

    func testAStreamTheUserAlreadyStoppedIsNotAFailure() {
        XCTAssertFalse(OverviewNativePreviewStream.isStopFailure(SCStreamError(.userStopped)))
    }

    func testOtherStreamErrorsAreFailures() {
        XCTAssertTrue(OverviewNativePreviewStream.isStopFailure(SCStreamError(.internalError)))
        XCTAssertTrue(OverviewNativePreviewStream.isStopFailure(SCStreamError(.failedToStopAudioCapture)))
    }

    func testNonStreamErrorsAreFailures() {
        XCTAssertTrue(OverviewNativePreviewStream.isStopFailure(CancellationError()))
        XCTAssertTrue(OverviewNativePreviewStream.isStopFailure(NSError(domain: "test", code: -3808)))
    }

    func testDroppedStartCallbackResumesWithCancellationInsteadOfLeaking() async {
        do {
            try await OverviewNativePreviewStream.awaitStart { _ in
                // Drop the completion closure without invoking it.
            }
            XCTFail("Expected CancellationError when start callback is dropped")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testDuplicateStartCallbacksAreIgnoredAfterFirstResolution() async throws {
        try await OverviewNativePreviewStream.awaitStart { completion in
            completion(nil)
            completion(SampleError())
            completion(nil)
        }

        do {
            try await OverviewNativePreviewStream.awaitStart { completion in
                completion(SampleError())
                completion(nil)
            }
            XCTFail("Expected first error to propagate")
        } catch {
            XCTAssertTrue(error is SampleError)
        }
    }
}
