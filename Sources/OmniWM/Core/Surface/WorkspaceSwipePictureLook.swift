// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreVideo
import IOSurface
import QuartzCore

struct WorkspaceSwipePictureLook: Equatable, Sendable {
    private static let samplesPerSide = 24
    private static let opaqueCoverage = 0.95
    private static let washedOutGain = 0.2

    let coverage: Double
    let luminance: Double

    init(coverage: Double, luminance: Double) {
        self.coverage = coverage
        self.luminance = luminance
    }

    init?(surface: IOSurface, contentsRect: CGRect) {
        let pixelWidth = surface.width
        let pixelHeight = surface.height
        let bytesPerRow = surface.bytesPerRow
        guard surface.pixelFormat == kCVPixelFormatType_32BGRA,
              pixelWidth > 0, pixelHeight > 0, bytesPerRow >= pixelWidth * 4,
              contentsRect.origin.x.isFinite, contentsRect.origin.y.isFinite,
              contentsRect.size.width.isFinite, contentsRect.size.height.isFinite,
              surface.lock(options: .readOnly, seed: nil) == KERN_SUCCESS
        else { return nil }
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let base = UnsafeRawPointer(surface.baseAddress)
        let width = CGFloat(pixelWidth)
        let height = CGFloat(pixelHeight)
        let maxX = CGFloat(pixelWidth - 1)
        let maxY = CGFloat(pixelHeight - 1)
        let side = CGFloat(Self.samplesPerSide)
        self.init { column, row in
            let rawX = (contentsRect.minX + contentsRect.width * (CGFloat(column) + 0.5) / side) * width
            let rawY = (contentsRect.minY + contentsRect.height * (CGFloat(row) + 0.5) / side) * height
            let clampedX = min(max(rawX.isNaN ? 0 : rawX, 0), maxX)
            let clampedY = min(max(rawY.isNaN ? 0 : rawY, 0), maxY)
            let x = max(0, min(Int(clampedX), pixelWidth - 1))
            let y = max(0, min(Int(clampedY), pixelHeight - 1))
            let offset = y * bytesPerRow + x * 4
            return base.loadUnaligned(fromByteOffset: offset, as: SIMD4<UInt8>.self)
        }
    }

    init?(image: CGImage, region: CGRect) {
        let side = Self.samplesPerSide
        guard let cropped = image.cropping(to: region), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ), let base = context.data.map({ UnsafeRawPointer($0) })
        else { return nil }
        context.interpolationQuality = .none
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: side, height: side))
        self.init { column, row in
            base.loadUnaligned(fromByteOffset: (row * side + column) * 4, as: SIMD4<UInt8>.self)
        }
    }

    private init(bgraAt pixel: (Int, Int) -> SIMD4<UInt8>) {
        var sum = SIMD4<Double>.zero
        for row in 0 ..< Self.samplesPerSide {
            for column in 0 ..< Self.samplesPerSide {
                sum += SIMD4<Double>(pixel(column, row))
            }
        }
        let mean = sum / Double(Self.samplesPerSide * Self.samplesPerSide * 255)
        coverage = mean.w
        luminance = 0.0722 * mean.x + 0.7152 * mean.y + 0.2126 * mean.z
    }

    var canBeWashedOut: Bool {
        coverage > Self.opaqueCoverage && luminance > Self.washedOutGain
    }

    var needsBlur: Bool {
        coverage < Self.opaqueCoverage
    }

    func isWashedOut(comparedWith onScreen: Self) -> Bool {
        canBeWashedOut && luminance - onScreen.luminance > Self.washedOutGain
    }
}

extension WorkspaceSwipePreview {
    func hasWashedOutPicture(among items: [Item]) -> Bool {
        !washedOutApps.isEmpty && items.contains { washedOutApps.contains($0.token.pid) }
    }

    func compareSourcePictures(with snapshot: SourceSnapshot) {
        for item in warmedSource {
            guard let state = freshness[item.handle], now() - state.capturedAt < freshnessTTL,
                  let frame = state.frame,
                  let picture = WorkspaceSwipePictureLook(surface: frame.surface, contentsRect: frame.contentsRect)
            else { continue }
            guard picture.canBeWashedOut else {
                washedOutApps.remove(item.token.pid)
                continue
            }
            guard let onScreen = snapshot.look(in: item.frame) else { continue }
            if picture.isWashedOut(comparedWith: onScreen) {
                washedOutApps.insert(item.token.pid)
            } else {
                washedOutApps.remove(item.token.pid)
            }
        }
    }

    func traceDisplayPicture(_ snapshot: SourceSnapshot, of items: [Item]) {
        guard TrackpadScrollTrace.shared.isActive else { return }
        let age = snapshotState.capturedAt.map { now() - $0 }
        for item in items {
            TrackpadScrollTrace.record(.workspacePicture(
                windowId: item.token.windowId, incoming: false, route: "display",
                look: snapshot.look(in: item.frame), age: age
            ))
        }
    }

    func traceWindowPictures() {
        guard TrackpadScrollTrace.shared.isActive else { return }
        for (handle, layers) in contents {
            let age = freshness[handle].map { now() - $0.capturedAt }
            for content in layers {
                guard let frame = content.preview else { continue }
                TrackpadScrollTrace.record(.workspacePicture(
                    windowId: handle.token.windowId, incoming: !content.isSource, route: "window",
                    look: WorkspaceSwipePictureLook(surface: frame.surface, contentsRect: frame.contentsRect), age: age
                ))
            }
        }
    }
}

extension WorkspaceSwipePreview.SourceSnapshot {
    func look(in frame: CGRect) -> WorkspaceSwipePictureLook? {
        let area = key.frame
        guard !frame.isNull, !frame.isInfinite,
              frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.size.hasFinitePositiveDimensions(),
              area.size.hasFinitePositiveDimensions(),
              area.insetBy(dx: -1, dy: -1).contains(frame)
        else { return nil }
        let scale = CGSize(width: CGFloat(image.width) / area.width, height: CGFloat(image.height) / area.height)
        return WorkspaceSwipePictureLook(image: image, region: CGRect(
            x: (frame.minX - area.minX) * scale.width, y: (area.maxY - frame.maxY) * scale.height,
            width: frame.width * scale.width, height: frame.height * scale.height
        ))
    }
}
