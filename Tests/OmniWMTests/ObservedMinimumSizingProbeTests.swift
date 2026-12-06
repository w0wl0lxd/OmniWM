// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class ObservedMinimumSizingProbeTests: XCTestCase {
    private let display = NiriGatherFixture.monitor(displayId: 1)

    // Windows 1 and 2 share one column. Window 3 has its own column. All three report a learned minimum of 701.
    private func makeFixture() throws -> (NiriGatherFixture, WorkspaceDescriptor.ID) {
        let base = try NiriGatherFixture(
            prefix: "sizing-probe", monitors: [display], workspaces: [.init(name: "1", monitor: display)]
        )
        let workspaceId = base.workspace("1")
        base.add([1, 2, 3], to: workspaceId)
        XCTAssertTrue(base.manager.setActiveWorkspace(workspaceId, on: display.id))
        let first = try XCTUnwrap(base.node(1, in: workspaceId))
        let second = try XCTUnwrap(base.node(2, in: workspaceId))
        let column = try XCTUnwrap(base.engine.column(of: first))
        var state = ViewportState()
        base.manager.withEngineMutationScope {
            XCTAssertTrue(
                base.engine.consumeWindow(
                    second,
                    into: column,
                    enteringFrom: .right,
                    context: .init(
                        workspaceId: workspaceId,
                        motion: .disabled,
                        workingFrame: CGRect(x: 0, y: 0, width: 1200, height: 800),
                        gaps: 12,
                        orientation: .horizontal
                    ),
                    state: &state
                )
            )
        }
        XCTAssertEqual(base.layout(workspaceId), [[1, 2], [3]])
        base.select(1, in: workspaceId)
        for id in 1 ... 3 {
            XCTAssertTrue(base.manager.setObservedSizeEvidence(
                ObservedSizeEvidence(minSize: CGSize(width: 701, height: 1)), for: base.token(id)
            ))
        }
        return (base, workspaceId)
    }

    private func learnedWidth(_ id: Int, in base: NiriGatherFixture) -> CGFloat? {
        base.manager.observedSizeEvidence(for: base.token(id))?.minSize.width
    }

    func testAContainerWidthCommandProbesEveryWindowInTheColumnOnce() throws {
        let (base, _) = try makeFixture()
        defer { base.controller.layoutRefreshController.resetState() }

        XCTAssertTrue(base.handler.setContainerPrimarySpan(.setFixed(427)))

        XCTAssertEqual(learnedWidth(1, in: base), 1)
        XCTAssertEqual(learnedWidth(2, in: base), 1)
        XCTAssertEqual(learnedWidth(3, in: base), 701)
        XCTAssertEqual(base.manager.observedSizeEvidence(for: base.token(1))?.probedTarget.width, 427)

        for id in 1 ... 3 {
            XCTAssertTrue(base.manager.setObservedSizeEvidence(
                ObservedSizeEvidence(
                    minSize: CGSize(width: 701, height: 1),
                    probedTarget: base.manager.observedSizeEvidence(for: base.token(id))?.probedTarget ?? .zero
                ),
                for: base.token(id)
            ))
        }
        XCTAssertTrue(base.handler.setContainerPrimarySpan(.setFixed(427)))

        XCTAssertEqual(learnedWidth(1, in: base), 701)
        XCTAssertEqual(learnedWidth(2, in: base), 701)
    }

    func testANonWidthSizingCommandDoesNotProbe() throws {
        let (base, _) = try makeFixture()
        defer { base.controller.layoutRefreshController.resetState() }

        XCTAssertTrue(base.handler.setWindowPrimarySpan(.setFixed(300)))

        for id in 1 ... 3 {
            XCTAssertEqual(learnedWidth(id, in: base), 701)
            XCTAssertEqual(base.manager.observedSizeEvidence(for: base.token(id))?.probedTarget, .zero)
        }
    }
}
