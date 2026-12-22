// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import XCTest

@MainActor
final class HiddenBarPanelGeometryTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1200, height: 800)

    func testDrawerSitsFlushOnEveryWorkspaceBarEdgeWithEarsWhenItFits() {
        let bars: [(PopupAttachment.Edge, CGRect)] = [
            (.below, CGRect(x: 450, y: 760, width: 300, height: 24)),
            (.above, CGRect(x: 450, y: 16, width: 300, height: 24)),
            (.right, CGRect(x: 16, y: 250, width: 24, height: 300)),
            (.left, CGRect(x: 1160, y: 250, width: 24, height: 300))
        ]
        for (edge, bar) in bars {
            let vertical = edge == .left || edge == .right
            let layout = attachedPlacement(bar: bar, edge: edge)
                .layout(size: vertical ? CGSize(width: 24, height: 80) : CGSize(width: 80, height: 24))
            let body = screenRect(layout.body, in: layout)
            XCTAssertTrue(layout.hasEars, "\(edge)")
            XCTAssertFalse(layout.squaresBar, "\(edge)")
            XCTAssertFalse(body.intersects(bar), "\(edge)")
            switch edge {
            case .below:
                XCTAssertEqual(body.maxY, bar.minY)
                XCTAssertEqual(layout.frame.maxY, bar.minY)
            case .above:
                XCTAssertEqual(body.minY, bar.maxY)
                XCTAssertEqual(layout.frame.minY, bar.maxY)
            case .right:
                XCTAssertEqual(body.minX, bar.maxX)
                XCTAssertEqual(layout.frame.minX, bar.maxX)
            case .left:
                XCTAssertEqual(body.maxX, bar.minX)
                XCTAssertEqual(layout.frame.maxX, bar.minX)
            }
            XCTAssertTrue(screen.contains(layout.frame), "\(edge)")
        }
    }

    func testContourStaysInsidePanelAndOwnsItsJoin() throws {
        for edge in [PopupAttachment.Edge.below, .above, .left, .right] {
            let vertical = edge == .left || edge == .right
            let cases: [(span: CGFloat, ears: Bool, squaresBar: Bool)] = [
                (116, false, true), (140, false, true), (141, true, false), (164, true, false), (300, true, false)
            ]
            for (span, expectedEars, expectedSquaresBar) in cases {
                let bar = CGRect(x: 500, y: 350, width: vertical ? 24 : span, height: vertical ? span : 24)
                let size = vertical ? CGSize(width: 24, height: 100) : CGSize(width: 100, height: 24)
                let layout = attachedPlacement(bar: bar, edge: edge).layout(size: size)
                let contour = layout.contour(edge: edge)
                let bounds = CGRect(origin: .zero, size: layout.frame.size)
                let seam = try XCTUnwrap(layout.seam)
                XCTAssertTrue(bounds.contains(contour.boundingRect), "\(edge) \(span)")
                XCTAssertTrue(contour.contains(CGPoint(x: layout.body.midX, y: layout.body.midY)), "\(edge) \(span)")
                XCTAssertTrue(contour.contains(CGPoint(x: seam.midX, y: seam.midY)), "\(edge) \(span)")
                XCTAssertEqual(layout.hasEars, expectedEars, "\(edge) \(span)")
                XCTAssertEqual(layout.squaresBar, expectedSquaresBar, "\(edge) \(span)")
            }
        }
    }

    func testEarsCurveIntoTheBarEdge() throws {
        let bar = CGRect(x: 450, y: 760, width: 300, height: 24)
        let layout = attachedPlacement(bar: bar, edge: .below).layout(size: CGSize(width: 80, height: 24))
        let contour = layout.contour(edge: .below)
        let body = layout.body

        XCTAssertTrue(contour.contains(CGPoint(x: body.minX - 1, y: body.minY + 1)))
        XCTAssertTrue(contour.contains(CGPoint(x: body.maxX + 1, y: body.minY + 1)))
        XCTAssertFalse(contour.contains(CGPoint(x: body.minX - 7, y: body.minY + 7)))
        XCTAssertFalse(contour.contains(CGPoint(x: body.maxX + 7, y: body.minY + 7)))
        XCTAssertEqual(try XCTUnwrap(layout.seam).width, body.width + 16)
    }

    func testDrawerTooWideForEarsMergesWithTheBar() throws {
        let bar = CGRect(x: 500, y: 760, width: 116, height: 24)
        let layout = attachedPlacement(bar: bar, edge: .below).layout(size: CGSize(width: 80, height: 24))
        let body = screenRect(layout.body, in: layout)

        XCTAssertFalse(layout.hasEars)
        XCTAssertTrue(layout.squaresBar)
        XCTAssertEqual(body.minX, bar.minX)
        XCTAssertEqual(body.maxX, bar.maxX)
        XCTAssertEqual(screenRect(try XCTUnwrap(layout.seam), in: layout).width, bar.width)
    }

    func testSolidBlackBarKeepsEarsUpToItsSquareEnds() {
        let bar = CGRect(x: 500, y: 760, width: 116, height: 24)
        let layout = attachedPlacement(bar: bar, edge: .below, style: .solidBlack)
            .layout(size: CGSize(width: 80, height: 24))

        XCTAssertTrue(layout.hasEars)
        XCTAssertFalse(layout.squaresBar)
    }

    func testDrawerWiderThanTheBarExtendsPastBothEnds() throws {
        let bar = CGRect(x: 500, y: 760, width: 116, height: 24)
        let reach = WorkspaceBarGeometry.cornerRadius * HiddenBarPanelPlacement.continuousCornerReach
        for (width, expected) in [(CGFloat(130), 116 + reach * 2), (200, 200)] {
            let layout = attachedPlacement(bar: bar, edge: .below).layout(size: CGSize(width: width, height: 24))
            let body = screenRect(layout.body, in: layout)
            XCTAssertTrue(layout.squaresBar)
            let origin = (bar.minX + bar.maxX - expected) / 2
            XCTAssertEqual(body.width, origin + expected - origin)
            XCTAssertEqual(body.midX, bar.midX)
            XCTAssertEqual(screenRect(try XCTUnwrap(layout.seam), in: layout).minX, bar.minX)
            XCTAssertEqual(screenRect(try XCTUnwrap(layout.seam), in: layout).maxX, bar.maxX)
        }
    }

    func testDrawerThicknessFollowsTheBar() throws {
        let top = attachedPlacement(bar: CGRect(x: 450, y: 760, width: 300, height: 28), edge: .below)
        let side = attachedPlacement(bar: CGRect(x: 16, y: 250, width: 30, height: 300), edge: .right)
        XCTAssertEqual(top.cellHeight, 24)
        XCTAssertEqual(side.cellHeight, 26)
        XCTAssertEqual(try luauSize([31, 34], top).height, 28)
        XCTAssertEqual(try luauSize([31, 34], side).height, 26 * 2 + 8)
    }

    func testSideAttachmentWrapsLongStripIntoColumnsWithinScreen() throws {
        let screen = CGRect(x: 0, y: 0, width: 800, height: 700)
        let bar = CGRect(x: 20, y: 200, width: 30, height: 300)
        let placement = attachedPlacement(bar: bar, edge: .right, screen: screen)
        let widths = Array(repeating: CGFloat(24), count: 40)
        let size = try luauSize(widths, placement)
        let layout = placement.layout(size: size)
        let body = screenRect(layout.body, in: layout)

        XCTAssertEqual(size, CGSize(width: 54, height: 684))
        XCTAssertGreaterThanOrEqual(body.minY, screen.minY + 8)
        XCTAssertLessThanOrEqual(body.maxY, screen.maxY - 8)
        XCTAssertEqual(layout.frame.minX, bar.maxX)
        XCTAssertLessThanOrEqual(layout.frame.maxX, screen.maxX - 8)
    }

    func testSideBarsUseUprightVerticalStrips() throws {
        for (edge, x) in [(PopupAttachment.Edge.right, CGFloat(16)), (.left, CGFloat(1160))] {
            let placement = attachedPlacement(bar: CGRect(x: x, y: 250, width: 24, height: 300), edge: edge)
            XCTAssertTrue(placement.isVertical)
            XCTAssertEqual(try luauSize([24, 40, 24], placement), CGSize(width: 44, height: 68))
        }
    }

    func testTopAndBottomBarsKeepHorizontalRows() throws {
        for (edge, y) in [(PopupAttachment.Edge.below, CGFloat(760)), (.above, CGFloat(16))] {
            let placement = attachedPlacement(bar: CGRect(x: 450, y: y, width: 300, height: 24), edge: edge)
            XCTAssertFalse(placement.isVertical)
            XCTAssertEqual(try luauSize([24, 40, 24], placement), CGSize(width: 96, height: 24))
        }
    }

    func testVerticalColumnsKeepWideItemsAndPartialColumn() throws {
        let placement = attachedPlacement(
            bar: CGRect(x: 16, y: 16, width: 24, height: 40), edge: .right,
            screen: CGRect(x: 0, y: 0, width: 800, height: 72)
        )
        XCTAssertEqual(try luauSize([24, 40, 30], placement), CGSize(width: 76, height: 48))
    }

    func testDetachedPanelKeepsExistingPopupPlacement() {
        let attachment = PopupAttachment(anchor: CGPoint(x: 600, y: 780))
        let placement = HiddenBarPanelPlacement(attachment: attachment, visibleFrame: screen)
        let size = CGSize(width: 140, height: 24)
        let layout = placement.layout(size: size)

        XCTAssertNil(layout.seam)
        XCTAssertFalse(layout.hasEars)
        XCTAssertFalse(layout.squaresBar)
        XCTAssertEqual(layout.frame, attachment.frame(size: size, visibleFrame: screen))
        XCTAssertEqual(layout.body, CGRect(origin: .zero, size: size))
    }

    func testNarrowScreenPinsToMinX() {
        let narrow = CGRect(x: 100, y: 0, width: 150, height: 900)
        let frame = PopupAttachment(anchor: CGPoint(x: 175, y: 900))
            .frame(size: CGSize(width: 200, height: 60), visibleFrame: narrow)
        XCTAssertEqual(frame.minX, narrow.minX + 8)
    }

    func testBarSizeEmptyIsCompact() throws {
        XCTAssertEqual(try luauSize([], detachedPlacement(maxContentWidth: 600)), CGSize(width: 140, height: 24))
    }

    func testBarSizeSingleRowWhenItemsFit() throws {
        let size = try luauSize([30, 30, 30], detachedPlacement(maxContentWidth: 600))
        XCTAssertEqual(size, CGSize(width: 30 * 3 + 8, height: 20 + 4))
    }

    func testRowRangesGreedyBoundaries() throws {
        let width70 = try luauSize([30, 30, 30], detachedPlacement(maxContentWidth: 70))
        XCTAssertEqual(width70.height, 2 * 20 + 2 + 4)
        XCTAssertEqual(width70.width, 68)
        XCTAssertEqual(try luauSize([30, 30, 30], detachedPlacement(maxContentWidth: 59)).height, 3 * 20 + 2 * 2 + 4)
    }

    func testRowRangesOversizeItemGetsOwnRow() throws {
        XCTAssertEqual(try luauSize([200, 30], detachedPlacement(maxContentWidth: 100)).height, 2 * 20 + 2 + 4)
    }

    func testGlyphDisplayWidthKeepsNativeWidth() throws {
        XCTAssertEqual(try luauSize([40], detachedPlacement(maxContentWidth: 600)).width, 40 + 8)
        XCTAssertEqual(try luauSize([30.2], detachedPlacement(maxContentWidth: 600)).width, 31 + 8)
    }

    func testGlyphDisplayWidthGuaranteesMinimumTarget() throws {
        XCTAssertEqual(try luauSize([16], detachedPlacement(maxContentWidth: 600)).width, 20 + 8)
    }

    func testNonFiniteGeometryInputsProduceFiniteLayout() {
        let nonFiniteBar = HiddenBarPanelPlacement.WorkspaceBar(
            monitorId: .init(displayId: 92_201),
            frame: CGRect(x: CGFloat.nan, y: 0, width: CGFloat.infinity, height: -5),
            backgroundStyle: .material,
            backgroundOpacity: 0.6
        )
        let placement = HiddenBarPanelPlacement(
            attachment: PopupAttachment(anchor: CGPoint(x: CGFloat.nan, y: CGFloat.infinity)),
            visibleFrame: CGRect(x: CGFloat.nan, y: CGFloat.nan, width: CGFloat.infinity, height: CGFloat.nan),
            workspaceBar: nonFiniteBar
        )

        XCTAssertEqual(placement.cellHeight, 20)
        XCTAssertEqual(placement.maxContentWidth, 1)
        XCTAssertEqual(placement.maxContentHeight, 1)
        let layout = placement.layout(size: CGSize(width: CGFloat.nan, height: -10))
        XCTAssertTrue(layout.frame.origin.x.isFinite)
        XCTAssertTrue(layout.frame.origin.y.isFinite)
        XCTAssertTrue(layout.frame.size.hasFinitePositiveDimensions())
        XCTAssertTrue(layout.body.origin.x.isFinite)
        XCTAssertTrue(layout.body.origin.y.isFinite)
        XCTAssertTrue(layout.body.size.hasFinitePositiveDimensions())
    }

    func testDrawerWiderThanBarOffScreenClampsSeamWithoutCrashing() throws {
        let visible = CGRect(x: 0, y: 0, width: 300, height: 800)
        let bar = CGRect(x: 400, y: 760, width: 80, height: 24)
        let placement = attachedPlacement(bar: bar, edge: .below, screen: visible)
        let layout = placement.layout(size: CGSize(width: 140, height: 24))
        let seam = try XCTUnwrap(layout.seam)
        XCTAssertTrue(layout.frame.origin.x.isFinite)
        XCTAssertGreaterThanOrEqual(seam.width, 0)
    }

    private func luauSize(_ widths: [CGFloat], _ placement: HiddenBarPanelPlacement) throws -> CGSize {
        let widget = try ShellRenderedWidget("hidden-bar")
        widget.set("hiddenBar") {
            ShellHiddenBarData(
                enabled: true,
                available: true,
                items: widths.enumerated().map {
                    ShellHiddenBarItem(
                        id: "app#\($0.offset)",
                        name: "",
                        image: nil,
                        width: Double($0.element),
                        height: 16
                    )
                },
                maxWidth: Double(placement.maxContentWidth),
                maxHeight: Double(placement.maxContentHeight),
                cell: Double(placement.cellHeight),
                vertical: placement.isVertical
            ).write(into: &$0)
        }
        widget.layoutPopout()
        return widget.surface.size
    }

    func testBelowAttachmentDetachesBelowVisibleFrameMaxYOnNotchedDisplay() {
        let notchedVisible = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let overlappingBar = CGRect(x: 0, y: 958, width: 1512, height: 24)
        let placement = attachedPlacement(bar: overlappingBar, edge: .below, screen: notchedVisible)
        let layout = placement.layout(size: CGSize(width: 140, height: 24))
        let body = screenRect(layout.body, in: layout)

        XCTAssertNil(placement.join)
        XCTAssertNil(layout.seam)
        XCTAssertFalse(layout.hasEars)
        XCTAssertFalse(layout.squaresBar)
        XCTAssertLessThanOrEqual(body.maxY, notchedVisible.maxY)
        XCTAssertEqual(body.maxY, notchedVisible.maxY)
        XCTAssertTrue(notchedVisible.contains(layout.frame))

        let compactOverlappingBar = CGRect(x: 698, y: 958, width: 116, height: 24)
        let compactPlacement = attachedPlacement(bar: compactOverlappingBar, edge: .below, screen: notchedVisible)
        let compactLayout = compactPlacement.layout(size: CGSize(width: 80, height: 24))
        let compactBody = screenRect(compactLayout.body, in: compactLayout)
        XCTAssertNil(compactPlacement.join)
        XCTAssertNil(compactLayout.seam)
        XCTAssertEqual(compactBody.width, 80)
        XCTAssertEqual(compactBody.maxY, notchedVisible.maxY)
        XCTAssertTrue(notchedVisible.contains(compactLayout.frame))
    }

    func testOffsetBarNearMonitorEdgeClampsDrawerWithinVisibleFrame() {
        let visible = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let edgeBar = CGRect(x: 0, y: 760, width: 116, height: 24)
        let placement = attachedPlacement(bar: edgeBar, edge: .below, screen: visible)
        let layout = placement.layout(size: CGSize(width: 80, height: 24))

        XCTAssertTrue(visible.contains(layout.frame))
        XCTAssertGreaterThanOrEqual(layout.frame.minX, visible.minX)
        XCTAssertLessThanOrEqual(layout.frame.maxX, visible.maxX)

        let offscreenBar = CGRect(x: -200, y: 760, width: 120, height: 24)
        let offscreenLayout = attachedPlacement(bar: offscreenBar, edge: .below, screen: visible)
            .layout(size: CGSize(width: 80, height: 24))
        XCTAssertTrue(visible.contains(offscreenLayout.frame))
    }

    private func detachedPlacement(maxContentWidth: CGFloat) -> HiddenBarPanelPlacement {
        HiddenBarPanelPlacement(
            attachment: PopupAttachment(anchor: CGPoint(x: 100, y: 800)),
            visibleFrame: CGRect(x: 0, y: 0, width: maxContentWidth + 24, height: 900)
        )
    }

    private func attachedPlacement(
        bar: CGRect,
        edge: PopupAttachment.Edge,
        screen: CGRect? = nil,
        style: WorkspaceBarSnapshot.BackgroundStyle = .material
    ) -> HiddenBarPanelPlacement {
        HiddenBarPanelPlacement(
            attachment: PopupAttachment(sourceFrame: bar, edge: edge), visibleFrame: screen ?? self.screen,
            workspaceBar: HiddenBarPanelPlacement.WorkspaceBar(
                monitorId: .init(displayId: 92_200),
                frame: bar, backgroundStyle: style, backgroundOpacity: 0.6
            )
        )
    }

    private func screenRect(_ local: CGRect, in layout: HiddenBarPanelLayout) -> CGRect {
        CGRect(
            x: layout.frame.minX + local.minX, y: layout.frame.maxY - local.maxY,
            width: local.width, height: local.height
        )
    }
}
