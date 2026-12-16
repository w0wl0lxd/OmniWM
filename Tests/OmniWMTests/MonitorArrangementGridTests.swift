// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

final class MonitorArrangementGridTests: XCTestCase {
    func testNearestCellRoundTripsCellFrameCenters() {
        let canvas = CGSize(width: 400, height: 300)
        let spacing: CGFloat = 8
        let fit = MonitorArrangementGeometry.gridFit(columns: 3, rows: 2, in: canvas, padding: 12, spacing: spacing)
        for column in 0 ..< 3 {
            for row in 0 ..< 2 {
                let frame = MonitorArrangementGeometry.cellFrame(column: column, row: row, fit: fit, spacing: spacing)
                let center = CGPoint(x: frame.midX, y: frame.midY)
                let nearest = MonitorArrangementGeometry.nearestCell(toPoint: center, fit: fit, spacing: spacing)
                XCTAssertEqual(nearest?.column, column)
                XCTAssertEqual(nearest?.row, row)
            }
        }
    }

    func testGridFitProducesSquareCellsWithinCanvas() {
        let canvas = CGSize(width: 400, height: 300)
        let fit = MonitorArrangementGeometry.gridFit(columns: 2, rows: 2, in: canvas, padding: 10, spacing: 6)
        XCTAssertEqual(fit.cellSize.width, fit.cellSize.height)
        XCTAssertGreaterThan(fit.cellSize.width, 0)
        let last = MonitorArrangementGeometry.cellFrame(column: 1, row: 1, fit: fit, spacing: 6)
        XCTAssertLessThanOrEqual(last.maxX, canvas.width - 10)
        XCTAssertLessThanOrEqual(last.maxY, canvas.height - 10)
    }

    func testRoutingTilesShareAPhysicalScaleAcrossRotationAndPixelDensities() throws {
        let cellSide: CGFloat = 128
        let panel = CGSize(width: 512, height: 256)
        let halfPanel = CGSize(width: panel.width / 2, height: panel.height / 2)
        let upright = CGSize(width: panel.height, height: panel.width)
        let landscape = CGSize(width: 2048, height: 1024)
        let portrait = CGSize(width: landscape.height, height: landscape.width)
        let sizes = try [(panel, landscape), (panel, portrait), (halfPanel, landscape)].map { reported, logical in
            try XCTUnwrap(Monitor.physicalSize(reported: reported, logical: logical))
        }
        XCTAssertEqual(sizes, [panel, upright, halfPanel])
        XCTAssertEqual(Monitor.physicalSize(reported: upright, logical: portrait), upright)

        let scale = cellSide / panel.width
        XCTAssertEqual(
            MonitorArrangementGeometry.routingTileSizes(for: sizes, cellSide: cellSide),
            sizes.map { CGSize(width: $0.width * scale, height: $0.height * scale) }
        )
    }

    func testRoutingTilesStayEqualUnlessRealSizeAlignmentHasEverySize() throws {
        let cell = CGSize(width: 128, height: 128)
        let frame = CGRect(x: 0, y: 0, width: 2048, height: 1024)
        let sized = Monitor(
            id: .init(displayId: 1), displayId: 1, frame: frame, visibleFrame: frame, hasNotch: false,
            physicalSize: CGSize(width: 512, height: 256), name: "Sized"
        )
        let unsized = Monitor(
            id: .init(displayId: 2), displayId: 2, frame: frame, visibleFrame: frame, hasNotch: false, name: "Unsized"
        )
        XCTAssertNil(Monitor.physicalSize(reported: .zero, logical: frame.size))
        XCTAssertEqual(
            MonitorArrangementGeometry.routingTileSizes(for: [sized, unsized], alignment: .center, cell: cell),
            [cell, cell]
        )
        XCTAssertEqual(
            MonitorArrangementGeometry.routingTileSizes(for: [sized, sized], alignment: .proportional, cell: cell),
            [cell, cell]
        )
        let physical = try XCTUnwrap(sized.physicalSize)
        let scale = cell.width / max(physical.width, physical.height)
        XCTAssertEqual(
            MonitorArrangementGeometry.routingTileSizes(for: [sized, sized], alignment: .center, cell: cell),
            Array(repeating: CGSize(width: physical.width * scale, height: physical.height * scale), count: 2)
        )
    }

    func testNearestCellHandlesDegenerateFit() {
        let fit = MonitorArrangementGeometry.gridFit(columns: 1, rows: 1, in: .zero, padding: 0, spacing: 0)
        let nearest = MonitorArrangementGeometry.nearestCell(toPoint: .zero, fit: fit, spacing: 0)
        XCTAssertNil(nearest)
    }

    func testDragSnapsSymmetricallyFromCellCenter() {
        let fit = MonitorArrangementGeometry.GridFit(
            cellSize: CGSize(width: 100, height: 60), origin: CGPoint(x: 12, y: 20)
        )
        for sign: CGFloat in [-1, 1] {
            for fraction: CGFloat in [0, 0.1, 0.49, 0.51, 1] {
                let point = CGPoint(x: 62 + sign * fraction * 108, y: 50 + sign * fraction * 68)
                let nearest = MonitorArrangementGeometry.nearestCell(toPoint: point, fit: fit, spacing: 8)
                let expected = fraction < 0.5 ? 0 : Int(sign)
                XCTAssertEqual(nearest?.column, expected)
                XCTAssertEqual(nearest?.row, expected)
            }
        }
    }

    func testZeroSpacingCentersAndMidpoints() {
        let fit = MonitorArrangementGeometry.GridFit(cellSize: CGSize(width: 80, height: 80), origin: .zero)
        for (x, expected) in [(40, 0), (80, 1), (120, 1), (0, -1)] {
            let cell = MonitorArrangementGeometry.nearestCell(toPoint: CGPoint(x: x, y: 40), fit: fit, spacing: 0)
            XCTAssertEqual(cell?.column, expected)
            XCTAssertEqual(cell?.row, 0)
        }
    }

    func testUnrepresentableDragsAreIgnored() {
        let fit = MonitorArrangementGeometry.GridFit(cellSize: CGSize(width: 80, height: 80), origin: .zero)
        for coordinate: CGFloat in [.infinity, -.infinity, .nan, .greatestFiniteMagnitude] {
            let point = CGPoint(x: coordinate, y: 40)
            XCTAssertNil(MonitorArrangementGeometry.nearestCell(toPoint: point, fit: fit, spacing: 8))
        }
        for gap: CGFloat in [-80, .infinity, .nan] {
            XCTAssertNil(MonitorArrangementGeometry.nearestCell(toPoint: .zero, fit: fit, spacing: gap))
        }
    }
}
