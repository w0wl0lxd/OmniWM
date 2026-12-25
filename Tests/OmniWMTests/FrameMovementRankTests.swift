// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

final class FrameMovementRankTests: XCTestCase {
    private let columns = (0 ..< 6).map { CGRect(x: CGFloat($0) * 700 - 1400, y: 20, width: 690, height: 900) }
    private let rows = (0 ..< 6).map { CGRect(x: 20, y: CGFloat($0) * 500 - 1000, width: 900, height: 490) }

    func testAStripStartsAtTheEdgeItMovesTowards() {
        XCTAssertEqual(order(columns, moved: CGVector(dx: -40, dy: 0)), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(order(columns, moved: CGVector(dx: 40, dy: 0)), [5, 4, 3, 2, 1, 0])
        XCTAssertEqual(order(rows, moved: CGVector(dx: 0, dy: -40)), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(order(rows, moved: CGVector(dx: 0, dy: 40)), [5, 4, 3, 2, 1, 0])
    }

    func testAResizedColumnGrowsAfterItsNeighboursMadeRoom() {
        let resized = columns[2]
        let grown = CGRect(x: resized.minX, y: resized.minY, width: resized.width + 60, height: resized.height)
        let neighbour = columns[3]

        XCTAssertLessThan(
            AXFrameMovementRank(from: neighbour, to: neighbour.offsetBy(dx: 60, dy: 0)),
            AXFrameMovementRank(from: resized, to: grown)
        )
    }

    func testUnknownAndUnchangedFramesKeepTheirQueueOrder() {
        let unknown = AXFrameMovementRank(from: nil, to: columns[0])
        let unchanged = AXFrameMovementRank(from: columns[5], to: columns[5].offsetBy(dx: 0.4, dy: 0))

        XCTAssertFalse(unknown < unchanged)
        XCTAssertFalse(unchanged < unknown)
    }

    private func order(_ frames: [CGRect], moved: CGVector) -> [Int] {
        let targets = frames.map { $0.offsetBy(dx: moved.dx, dy: moved.dy) }
        return [3, 0, 5, 1, 4, 2]
            .map { (index: $0, rank: AXFrameMovementRank(from: frames[$0], to: targets[$0])) }
            .sorted { $0.rank < $1.rank }
            .map(\.index)
    }
}
