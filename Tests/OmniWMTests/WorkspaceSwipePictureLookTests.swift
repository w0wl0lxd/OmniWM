// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import IOSurface
@testable import OmniWM
import QuartzCore
import XCTest

@MainActor
final class WorkspaceSwipePictureLookTests: XCTestCase {
    func testShadowLeavesTheWindowBodyClearAndFallsOutsideIt() throws {
        for scale in [CGFloat(1), 2] {
            let image = try XCTUnwrap(WorkspaceSwipeShadow.image(scale: scale))
            let side = CGFloat(image.width) / scale
            let margin = WorkspaceSwipeShadow.margin
            let corner = WorkspaceSwipeShadow.cornerRadius
            for body in [side / 2, margin + corner, side - margin - 1] {
                XCTAssertEqual(try alpha(image, x: side / 2, y: body, scale: scale), 0)
                XCTAssertEqual(try alpha(image, x: body, y: side / 2, scale: scale), 0)
            }
            let above = try alpha(image, x: side / 2, y: margin - 2, scale: scale)
            let below = try alpha(image, x: side / 2, y: side - margin + 1, scale: scale)
            XCTAssertGreaterThan(above, 0)
            XCTAssertGreaterThan(below, above)
            XCTAssertLessThan(below, 0.22)
        }
    }

    func testShadowLayerKeepsItsCornersAtNaturalSizeAroundTheWindow() throws {
        let frame = CGRect(x: 40, y: 60, width: 500, height: 300)
        let layer = WorkspaceSwipeShadow.makeLayer(around: frame, scale: 2)
        let image = try XCTUnwrap(WorkspaceSwipeShadow.image(scale: 2))
        XCTAssertEqual(
            layer.frame, frame.insetBy(dx: -WorkspaceSwipeShadow.margin, dy: -WorkspaceSwipeShadow.margin)
        )
        XCTAssertEqual(layer.contentsScale, 2)
        XCTAssertTrue(layer.contents as AnyObject? === image)
        XCTAssertEqual(layer.contentsCenter.midX, 0.5, accuracy: 0.001)
        XCTAssertEqual(layer.contentsCenter.width * CGFloat(image.width), 4, accuracy: 0.001)
    }

    func testBlurredWallpaperStaysOpaqueAndSmoothsAnEdge() throws {
        let size = CGSize(width: 1600, height: 800)
        let context = try makeContext(width: Int(size.width), height: Int(size.height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height))
        let wallpaper = try XCTUnwrap(context.makeImage())

        let glass = try XCTUnwrap(WorkspaceSwipeGlass.blurred(wallpaper, displaySize: size))

        XCTAssertLessThan(glass.width, wallpaper.width)
        XCTAssertEqual(
            CGFloat(glass.width) / CGFloat(glass.height), size.width / size.height, accuracy: 0.02
        )
        let middle = glass.height / 2
        let edge = glass.width / 2
        let dark = try pixel(glass, x: 0, y: middle)
        let soft = try pixel(glass, x: edge - 3, y: middle)
        let bright = try pixel(glass, x: glass.width - 1, y: middle)
        XCTAssertEqual(dark[0], 0, accuracy: 0.01)
        XCTAssertGreaterThan(soft[0], 0.1)
        XCTAssertLessThan(soft[0], 0.5)
        XCTAssertEqual(bright[0], 1, accuracy: 0.01)
        XCTAssertEqual([dark[3], soft[3], bright[3]], [1, 1, 1])
    }

    func testGlassShowsTheWallpaperRegionBehindTheWindow() throws {
        let display = CGRect(x: 100, y: 200, width: 1600, height: 800)
        let area = CGRect(x: 100, y: 240, width: 1600, height: 720)
        let window = CGRect(x: 500, y: 400, width: 800, height: 400)
        let image = try XCTUnwrap(makeContext(width: 4, height: 4).makeImage())

        let layer = WorkspaceSwipeGlass(image: image, displayFrame: display).makeLayer(behind: window, in: area)

        XCTAssertEqual(layer.frame, CGRect(x: 400, y: 160, width: 800, height: 400))
        XCTAssertEqual(layer.contentsRect, CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        XCTAssertEqual(layer.cornerRadius, WorkspaceSwipeShadow.cornerRadius)
        XCTAssertTrue(layer.masksToBounds)
        XCTAssertTrue(layer.contents as AnyObject? === image)
    }

    func testSilhouetteCoversOnlyTheWindows() {
        let area = CGRect(x: 100, y: 30, width: 1200, height: 750)
        let window = CGRect(x: 120, y: 50, width: 560, height: 700)
        let popup = CGRect(x: 700, y: 60, width: 10, height: 8)

        let silhouette = WorkspaceSwipeGlass.makeSilhouette(of: [window, popup], in: area)

        XCTAssertEqual(silhouette.frame, CGRect(x: 0, y: 0, width: 1200, height: 750))
        XCTAssertNil(silhouette.backgroundColor)
        XCTAssertEqual(silhouette.sublayers?.map(\.frame), [
            CGRect(x: 20, y: 20, width: 560, height: 700), CGRect(x: 600, y: 30, width: 10, height: 8)
        ])
        XCTAssertEqual(silhouette.sublayers?.map(\.cornerRadius), [WorkspaceSwipeShadow.cornerRadius, 4])
        XCTAssertEqual(silhouette.sublayers?.map { $0.backgroundColor?.alpha }, [1, 1])
    }

    func testDisplayPictureKeepsWallpaperBehindWindowsButMasksDisplaySizedOverlays() {
        let desktop = Int(CGWindowLevelForKey(.desktopWindow))
        let icons = Int(CGWindowLevelForKey(.desktopIconWindow))
        let normal = Int(CGWindowLevelForKey(.normalWindow))
        XCTAssertEqual(
            [desktop - 2, desktop - 1, desktop, icons, normal].map(WorkspaceSwipeDisplaySnapshot.isWallpaper),
            [false, true, true, false, false]
        )
        XCTAssertEqual(
            [desktop, icons, normal].map(WorkspaceSwipeDisplaySnapshot.isAboveDesktop), [false, false, true]
        )

        let display = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let area = CGRect(x: 0, y: 30, width: 1200, height: 750)
        let window = CGRect(x: 20, y: 50, width: 560, height: 700)
        let elsewhere = window.offsetBy(dx: 0, dy: 900)
        XCTAssertEqual(
            WorkspaceSwipeDisplaySnapshot.maskedFrames([display, window, elsewhere, area], in: area, display: display),
            [window, area]
        )
    }

    func testPictureLookReadsAlphaAndLuminanceOfTheVisibleContent() throws {
        let glass = try makeFrame(bgra: [0, 0, 0, 128])
        let terminal = try XCTUnwrap(
            WorkspaceSwipePictureLook(surface: glass.surface, contentsRect: glass.contentsRect)
        )
        XCTAssertEqual(terminal.coverage, 128.0 / 255, accuracy: 0.001)
        XCTAssertEqual(terminal.luminance, 0, accuracy: 0.001)

        let context = try makeContext(width: 100, height: 100)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 50, width: 100, height: 50))
        let image = try XCTUnwrap(context.makeImage())
        let top = try XCTUnwrap(
            WorkspaceSwipePictureLook(image: image, region: CGRect(x: 0, y: 0, width: 100, height: 50))
        )
        let bottom = try XCTUnwrap(
            WorkspaceSwipePictureLook(image: image, region: CGRect(x: 0, y: 50, width: 100, height: 50))
        )
        XCTAssertEqual(top.coverage, 1, accuracy: 0.001)
        XCTAssertEqual(top.luminance, 1, accuracy: 0.001)
        XCTAssertEqual(bottom.coverage, 0, accuracy: 0.001)
    }

    func testOnlyAnOpaquePictureBrighterThanTheScreenIsWashedOut() {
        let dark = WorkspaceSwipePictureLook(coverage: 1, luminance: 0.2)
        let white = WorkspaceSwipePictureLook(coverage: 1, luminance: 0.9)
        XCTAssertTrue(white.isWashedOut(comparedWith: dark))
        XCTAssertFalse(white.isWashedOut(comparedWith: white))
        XCTAssertFalse(dark.isWashedOut(comparedWith: dark))
        XCTAssertFalse(WorkspaceSwipePictureLook(coverage: 0.5, luminance: 0.5).isWashedOut(comparedWith: dark))
    }

    func testWashedOutPictureStopsTheAppsSlidesUntilALaterPictureMatchesTheScreen() throws {
        let area = CGRect(x: 0, y: 0, width: 200, height: 100)
        let window = CGRect(x: 0, y: 0, width: 100, height: 100)
        let monitor = Monitor(
            id: .init(displayId: 997), displayId: 997, frame: area, visibleFrame: area,
            hasNotch: false, backingScale: 1, name: "Picture look test"
        )
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(), hasCaptureAccess: { false },
            captureDisplay: { _, _ in nil }, now: { 10 }
        )
        let context = try makeContext(width: 200, height: 100)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(area)
        let snapshot = try WorkspaceSwipePreview.SourceSnapshot(
            key: .init(monitor: monitor, frame: nil, workspace: nil), image: XCTUnwrap(context.makeImage()),
            windowFrames: [], reservation: XCTUnwrap(preview.capture.reserveSnapshot(bytes: 1))
        )
        let shown = WorkspaceSwipePreview.Item(
            handle: WindowHandle(id: WindowToken(pid: 7, windowId: 1)), frame: window
        )
        let sibling = WorkspaceSwipePreview.Item(
            handle: WindowHandle(id: WindowToken(pid: 7, windowId: 2)), frame: window
        )
        let other = WorkspaceSwipePreview.Item(
            handle: WindowHandle(id: WindowToken(pid: 8, windowId: 3)), frame: window
        )
        preview.warmedSource = [shown]
        func compare(_ frame: OverviewPreviewFrame, capturedAt: TimeInterval) {
            preview.freshness[shown.handle] = .init(
                token: shown.token, frame: frame, size: nil, capturedAt: capturedAt
            )
            withExtendedLifetime(frame) { preview.compareSourcePictures(with: snapshot) }
        }
        let white = try makeFrame(bgra: [255, 255, 255, 255])
        let translucent = try makeFrame(bgra: [0, 0, 0, 128])

        compare(white, capturedAt: 1)
        XCTAssertFalse(preview.hasWashedOutPicture(among: [shown]))
        compare(white, capturedAt: 9)
        XCTAssertTrue(preview.hasWashedOutPicture(among: [other, sibling]))
        XCTAssertFalse(preview.hasWashedOutPicture(among: [other]))
        compare(translucent, capturedAt: 9)
        XCTAssertFalse(preview.hasWashedOutPicture(among: [shown, sibling]))
    }

    func testPictureTraceNamesTheRouteAndTheLook() {
        let recorder = TrackpadScrollTrace.shared
        recorder.beginCapture()
        defer {
            recorder.endCapture()
            recorder.releaseStorage()
        }
        TrackpadScrollTrace.record(.workspacePicture(
            windowId: 42, incoming: true, route: "window",
            look: WorkspaceSwipePictureLook(coverage: 0.5, luminance: 0.25), age: 1.5
        ))
        XCTAssertTrue(recorder.dump().contains(
            "workspace-picture win=42 side=incoming route=window alpha=0.5 luminance=0.25 age=1.5"
        ))
    }

    private func makeFrame(bgra: [UInt8]) throws -> OverviewPreviewFrame {
        let frame = try makeOverviewPreviewFrame(width: 32, height: 32)
        let surface = frame.surface
        XCTAssertEqual(surface.lock(options: [], seed: nil), KERN_SUCCESS)
        defer { surface.unlock(options: [], seed: nil) }
        for row in 0 ..< surface.height {
            for column in 0 ..< surface.width {
                for channel in 0 ..< 4 {
                    surface.baseAddress.storeBytes(
                        of: bgra[channel], toByteOffset: row * surface.bytesPerRow + column * 4 + channel,
                        as: UInt8.self
                    )
                }
            }
        }
        return frame
    }

    private func alpha(_ image: CGImage, x: CGFloat, y: CGFloat, scale: CGFloat) throws -> CGFloat {
        try pixel(image, x: Int(x * scale), y: Int(y * scale))[3]
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [CGFloat] {
        let cropped = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let context = try makeContext(width: 1, height: 1)
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return (0 ..< 4).map { CGFloat(bytes[$0]) / 255 }
    }

    private func makeContext(width: Int, height: Int) throws -> CGContext {
        try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
    }
}
