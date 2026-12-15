// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

struct NiriGestureStrip {
    let positions: [Double]
    let spans: [Double]
    let total: Double

    init?(columns: [NiriContainer], geometry: NiriViewportGeometry) {
        let key = geometry.orientation.renderedSpanKeyPath
        var positions = [Double]()
        var spans = [Double]()
        positions.reserveCapacity(columns.count)
        spans.reserveCapacity(columns.count)
        var end = 0.0
        var hasContent = false
        for column in columns {
            let span = Double(column[keyPath: key])
            guard span.isFinite, span >= 0 else { return nil }
            if span > 0 { hasContent = true }
            if !positions.isEmpty { end += Double(geometry.gap) }
            positions.append(end)
            spans.append(span)
            end += span
        }
        guard hasContent, end.isFinite else { return nil }
        self.positions = positions
        self.spans = spans
        total = end
    }
}

struct NiriGestureSnapPlan {
    struct Point {
        let viewPos: Double
        let columnIndex: Int
        var isOverscrollBoundary = false
    }

    struct Geometry {
        let strip: NiriGestureStrip
        let areas: ViewportFittingAreas
        let gap: CGFloat
        let gaps: Double
        let viewSpan: Double
        let sizeKeyPath: KeyPath<NiriContainer, CGFloat>
        let isCentering: Bool
        let viewport: NiriViewportGeometry
        private let centerOnOverflow: Bool

        init(
            viewport: NiriViewportGeometry,
            centerMode: CenterFocusedColumn,
            alwaysCenterSingleColumn: Bool,
            strip: NiriGestureStrip
        ) {
            let areas = ViewportFittingAreas(geometry: viewport)
            self.strip = strip
            self.areas = areas
            self.viewport = viewport
            gap = viewport.gap
            isCentering = centerMode == .always || (alwaysCenterSingleColumn && strip.spans.count <= 1)
            viewSpan = Double(areas.viewSpan)
            gaps = Double(viewport.gap)
            sizeKeyPath = areas.orientation.renderedSpanKeyPath
            centerOnOverflow = centerMode == .onOverflow
        }

        func centeredViewPosition(containerPosition: Double, column: NiriContainer) -> Double {
            let mode = column.effectiveSizingMode
            guard !mode.isFullscreen else { return containerPosition }

            let containerSpan = Double(column[keyPath: sizeKeyPath])
            let area = areas.area(for: mode)
            let areaSpan = Double(areas.span(of: area))
            let leadingStrut = Double(areas.origin(of: area))
            if areaSpan <= containerSpan {
                return containerPosition - leadingStrut
            }
            return containerPosition - (areaSpan - containerSpan) / 2.0 - leadingStrut
        }

        func snapPair(
            containerPosition: Double,
            column: NiriContainer,
            previousContainerSpan: Double?,
            nextContainerSpan: Double?
        ) -> (leading: Double, trailing: Double) {
            let containerSpan = Double(column[keyPath: sizeKeyPath])
            let mode = column.effectiveSizingMode

            if mode.isFullscreen {
                return (containerPosition, containerPosition + containerSpan)
            }

            let area = areas.area(for: mode)
            let areaSpan = Double(areas.span(of: area))
            let leadingStrut = Double(areas.origin(of: area))
            let trailingStrut = viewSpan - areaSpan - leadingStrut
            let padding = mode.isMaximized ? 0 : ((areaSpan - containerSpan) / 2.0).clamped(to: 0 ... gaps)
            let center = if areaSpan <= containerSpan {
                containerPosition - leadingStrut
            } else {
                containerPosition - (areaSpan - containerSpan) / 2.0 - leadingStrut
            }

            let leading = isOverflowing(nextContainerSpan, containerSpan: containerSpan, areaSpan: areaSpan)
                ? center
                : containerPosition - padding - leadingStrut
            let trailing = isOverflowing(previousContainerSpan, containerSpan: containerSpan, areaSpan: areaSpan)
                ? center + viewSpan
                : containerPosition + containerSpan + padding + trailingStrut
            return (leading, trailing)
        }

        private func isOverflowing(_ adjacentSpan: Double?, containerSpan: Double, areaSpan: Double) -> Bool {
            guard centerOnOverflow, let adjacentSpan else { return false }
            return CGFloat(adjacentSpan + 3.0 * gaps + containerSpan).roundedToPhysicalPixel(scale: areas.scale)
                > CGFloat(areaSpan).roundedToPhysicalPixel(scale: areas.scale)
        }
    }

    let geometry: Geometry
    let projectedViewPos: Double
    private(set) var closestPoint: Point?

    init(geometry: Geometry, projectedViewPos: Double) {
        self.projectedViewPos = projectedViewPos
        self.geometry = geometry
    }

    mutating func appendCenteredPoints(in columns: [NiriContainer]) {
        for (index, column) in columns.enumerated() {
            let viewPos = geometry.centeredViewPosition(
                containerPosition: geometry.strip.positions[index], column: column
            )
            appendPoint(viewPos, columnIndex: index)
        }
    }

    mutating func appendBoundedPoints(in columns: [NiriContainer], bounds: (leading: Double, trailing: Double)) {
        for (idx, col) in columns.enumerated() {
            let pair = geometry.snapPair(
                containerPosition: geometry.strip.positions[idx],
                column: col,
                previousContainerSpan: idx > 0
                    ? geometry.strip.spans[idx - 1]
                    : nil,
                nextContainerSpan: idx + 1 < columns.count
                    ? geometry.strip.spans[idx + 1]
                    : nil
            )
            appendPair(pair, columnIndex: idx, bounds: bounds)
        }
    }

    private mutating func appendPair(
        _ pair: (leading: Double, trailing: Double),
        columnIndex: Int,
        bounds: (leading: Double, trailing: Double)
    ) {
        if bounds.leading < pair.leading, pair.leading < bounds.trailing {
            appendPoint(pair.leading, columnIndex: columnIndex)
        }

        let trailingViewPos = pair.trailing - geometry.viewSpan
        if bounds.leading < trailingViewPos, trailingViewPos < bounds.trailing {
            appendPoint(trailingViewPos, columnIndex: columnIndex)
        }
    }

    mutating func appendPoint(_ viewPos: Double, columnIndex: Int, isOverscrollBoundary: Bool = false) {
        guard viewPos.isFinite else { return }
        if let closestPoint {
            let distance = abs(viewPos - projectedViewPos)
            let best = abs(closestPoint.viewPos - projectedViewPos)
            guard distance < best || (distance == best && viewPos < closestPoint.viewPos) else { return }
        }
        closestPoint = Point(
            viewPos: viewPos, columnIndex: columnIndex, isOverscrollBoundary: isOverscrollBoundary
        )
    }
}
