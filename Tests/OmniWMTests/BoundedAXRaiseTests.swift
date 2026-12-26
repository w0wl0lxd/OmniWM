// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
@testable import OmniWM
import Synchronization
import XCTest

@MainActor
final class BoundedAXRaiseTests: XCTestCase {
    private enum Step: Equatable {
        case setTimeout(Float), raise
    }

    private final class Journal: Sendable {
        let steps = Mutex<[Step]>([])

        func note(_ step: Step) {
            steps.withLock { $0.append(step) }
        }
    }

    func testMainActorRaiseIsBoundedAndLeavesTheFrameWriteTimeoutInForce() {
        for result in [AXError.success, .cannotComplete] {
            let journal = Journal()

            WindowFocusOperations.boundedRaise(messaging(result, journal: journal))(element)

            XCTAssertEqual(journal.steps.withLock { $0 }, [
                .setTimeout(AXWindowService.synchronousReadMessagingTimeout), .raise,
                .setTimeout(AXFrameMessenger.frameWriteTimeout)
            ])
        }
    }

    func testWorkerRaiseUsesTheFrameWriteTimeoutAndNeverResetsIt() {
        for result in [AXError.success, .cannotComplete] {
            let journal = Journal()

            XCTAssertEqual(BoundedAXRaise.worker(messaging(result, journal: journal))(element), result)

            XCTAssertEqual(
                journal.steps.withLock { $0 }, [.setTimeout(AXFrameMessenger.frameWriteTimeout), .raise]
            )
        }
    }

    private var element: AXUIElement {
        WindowAdmissionTestSupport.axRef(for: WindowToken(pid: 91_720, windowId: 91_721)).element
    }

    private func messaging(_ result: AXError, journal: Journal) -> BoundedAXRaise.Messaging {
        .init(
            setTimeout: { journal.note(.setTimeout($1)) },
            performRaise: { _ in
                journal.note(.raise)
                return result
            }
        )
    }
}
