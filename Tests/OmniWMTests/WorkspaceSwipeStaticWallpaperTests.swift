// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreVideo
@testable import OmniWM
import ScreenCaptureKit
import XCTest

@MainActor
final class WorkspaceSwipeStaticWallpaperTests: XCTestCase {
    private let frame = CGRect(x: 0, y: 0, width: 320, height: 200)

    func testMovingWorkspacesCarryNoWallpaperAcrossBeginUpdateAndReplace() async throws {
        let driver = OverviewPreviewTestDriver()
        let capture = driver.makeCapture(consumer: .workspaceSwipe, adoptsProvisionalPreviews: false)
        let wallpaperImage = try makeImage(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.3, alpha: 1))
        let cache = OverviewWallpaperCache()
        cache.desktopImageURL = { _ in nil }
        cache.captureWallpaper = { _ in wallpaperImage }
        let preview = WorkspaceSwipePreview(
            ownedWindowRegistry: OwnedWindowRegistry(),
            previewCapture: capture,
            backdrop: WorkspaceSwipeBackdrop(wallpaperCache: cache),
            hasCaptureAccess: { true },
            captureDisplay: { _, _ in nil }
        )
        defer {
            preview.stop()
            capture.clear()
            driver.finish()
        }

        let source = [item(101)]
        let destination = [item(102)]
        preview.warm(source: source, destination: destination, monitor: monitor)
        try await driver.waitForStarts(2)
        driver.completeAllStarts()
        for stream in driver.streams {
            try await publishWorkspaceSwipeTestFrame(through: stream, into: capture)
        }
        try await driver.waitForStops(2)

        XCTAssertTrue(preview.begin(source: source, destination: destination, monitor: monitor))
        let root = try XCTUnwrap(preview.panel?.contentView?.layer)
        let wallpaperLayer = try XCTUnwrap(root.sublayers?.first)
        XCTAssertTrue(wallpaperLayer.contents as AnyObject? === wallpaperImage)
        XCTAssertEqual(tree(root).filter { showsContents(of: wallpaperLayer, in: $0) }.count, 1)
        XCTAssertFalse(try movingLayers(preview).contains { showsContents(of: wallpaperLayer, in: $0) })
        let glass = try XCTUnwrap(preview.backdrop.glass(for: monitor)).image
        let glassLayer = try XCTUnwrap(root.sublayers?.first { $0.contents as AnyObject? === glass })
        XCTAssertEqual(glassLayer.frame, frame)
        XCTAssertTrue(glassLayer.mask === preview.glassMask)
        let windowLayers = try movingLayers(preview)
        XCTAssertFalse(windowLayers.contains { showsContents(of: glassLayer, in: $0) })
        for (layer, item) in try zip(movingWorkspaces(preview), source + destination) {
            let content = try XCTUnwrap(preview.contents[item.handle]?.first)
            let sublayers = try XCTUnwrap(layer.sublayers)
            XCTAssertEqual(sublayers.count, 2)
            XCTAssertTrue(sublayers[0] === content.shadow)
            XCTAssertTrue(sublayers[1] === content.layer)
        }

        preview.update(sourceOffset: CGVector(dx: -80, dy: 0), destinationOffset: CGVector(dx: 240, dy: 0))
        XCTAssertEqual(wallpaperLayer.affineTransform(), .identity)
        XCTAssertEqual(preview.sourceLayer?.affineTransform().tx, -80)
        XCTAssertEqual(preview.destinationLayer?.affineTransform().tx, 240)
        XCTAssertEqual(preview.sourceMask?.affineTransform().tx, -80)
        XCTAssertEqual(preview.destinationMask?.affineTransform().tx, 240)
        XCTAssertEqual(glassLayer.affineTransform(), .identity)

        let original = try XCTUnwrap(preview.sourceLayer)
        XCTAssertTrue(preview.replace(source: destination, destination: source, monitor: monitor))
        XCTAssertEqual(preview.sourceLayer?.affineTransform().tx, 240)
        preview.update(sourceOffset: CGVector(dx: 220, dy: 0), destinationOffset: CGVector(dx: 540, dy: 0))
        XCTAssertTrue(original.superlayer === root)
        XCTAssertEqual(original.affineTransform().tx, -100)
        preview.update(sourceOffset: .zero, destinationOffset: CGVector(dx: -320, dy: 0))
        XCTAssertNil(original.superlayer)
        XCTAssertTrue(root.sublayers?.first === wallpaperLayer)
        XCTAssertEqual(tree(root).filter { showsContents(of: wallpaperLayer, in: $0) }.count, 1)
        XCTAssertFalse(try movingLayers(preview).contains { showsContents(of: wallpaperLayer, in: $0) })
        XCTAssertFalse(try movingLayers(preview).contains { showsContents(of: glassLayer, in: $0) })
        let motion = WorkspaceSwipeMotion(cumulativeUnits: 0, timestamp: 0)
        let start = CACurrentMediaTime() + 1
        motion.animateToDestination(startTime: start, motion: .enabled, travelPixels: 200)
        let travel = CGVector(dx: 0, dy: 200)
        let renderer = WorkspaceSwipeSlideAnimator(motion: motion, travel: travel, scale: 1)
        preview.update(sourceOffset: travel, destinationOffset: .zero, animation: renderer)
        for layer in [preview.sourceLayer, preview.destinationLayer, preview.sourceMask, preview.destinationMask] {
            let spring = try XCTUnwrap(layer?.animation(forKey: "workspaceSlide.0") as? CASpringAnimation)
            XCTAssertEqual(spring.beginTime, start)
            XCTAssertEqual(spring.stiffness, 1000)
            XCTAssertEqual((spring.fromValue as? NSValue)?.pointValue, CGPoint(x: 0, y: -200))
        }
        for layer in [wallpaperLayer, glassLayer] {
            XCTAssertEqual(layer.frame, frame)
            XCTAssertEqual(layer.contentsRect, CGRect(x: 0, y: 0, width: 1, height: 1))
            XCTAssertNil(layer.animationKeys())
        }
        preview.update(sourceOffset: .zero, destinationOffset: .zero)
        XCTAssertNil(preview.sourceMask?.animationKeys())
        XCTAssertNil(preview.sourceLayer?.animationKeys())
    }

    func testSourceSnapshotDropsWallpaperWidgetsAndExcludedOwnedWindows() {
        let registry = OwnedWindowRegistry()
        let panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 80, height: 80),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        defer { panel.close() }
        panel.orderFrontRegardless()
        let excludedNumber = panel.windowNumber
        registry.register(
            panel,
            surfaceId: "test-excluded-surface",
            policy: SurfacePolicy(
                kind: .workspaceSwipe,
                hitTestPolicy: .passthrough,
                capturePolicy: .excluded,
                suppressesManagedFocusRecovery: false
            )
        )

        let desktopLayer = Int(CGWindowLevelForKey(.desktopWindow))
        let iconLayer = Int(CGWindowLevelForKey(.desktopIconWindow))
        let normalLayer = Int(CGWindowLevelForKey(.normalWindow))
        let floatingLayer = Int(CGWindowLevelForKey(.floatingWindow))

        XCTAssertFalse(WorkspaceSwipeDisplaySnapshot.shouldIncludeWindow(
            layer: desktopLayer - 1, windowNumber: 1, registry: registry
        ))
        XCTAssertFalse(WorkspaceSwipeDisplaySnapshot.shouldIncludeWindow(
            layer: desktopLayer, windowNumber: 2, registry: registry
        ))
        XCTAssertFalse(WorkspaceSwipeDisplaySnapshot.shouldIncludeWindow(
            layer: iconLayer + 2, windowNumber: 4, registry: registry
        ))
        XCTAssertFalse(WorkspaceSwipeDisplaySnapshot.shouldIncludeWindow(
            layer: iconLayer, windowNumber: 3, registry: registry
        ))
        XCTAssertFalse(WorkspaceSwipeDisplaySnapshot.shouldIncludeWindow(
            layer: normalLayer, windowNumber: excludedNumber, registry: registry
        ))
        XCTAssertTrue(WorkspaceSwipeDisplaySnapshot.shouldIncludeWindow(
            layer: normalLayer, windowNumber: 999_001, registry: registry
        ))
        XCTAssertTrue(WorkspaceSwipeDisplaySnapshot.shouldIncludeWindow(
            layer: floatingLayer, windowNumber: 999_002, registry: registry
        ))
    }

    func testSourceSnapshotConfigurationUsesTransparentBackground() throws {
        let config = try XCTUnwrap(WorkspaceSwipeDisplaySnapshot.makeConfiguration(
            frame: frame, displayFrame: frame, backingScale: 2
        ))
        let window = SCStreamConfiguration()
        PreviewCaptureFormat.configure(window)
        for format in [config, window] {
            XCTAssertEqual(format.colorSpaceName as String, CGColorSpace.sRGB as String)
            XCTAssertEqual(format.pixelFormat, kCVPixelFormatType_32BGRA)
            XCTAssertEqual(format.captureDynamicRange, .SDR)
            XCTAssertFalse(format.shouldBeOpaque)
            XCTAssertEqual(format.backgroundColor.alpha, 0)
        }
        XCTAssertFalse(config.ignoreShadowsDisplay)
        XCTAssertFalse(config.shouldBeOpaque)
        XCTAssertEqual(config.width, Int(frame.width * 2))
        XCTAssertEqual(config.height, Int(frame.height * 2))
        XCTAssertFalse(config.showsCursor)
        XCTAssertFalse(config.capturesAudio)
    }

    private func movingLayers(_ preview: WorkspaceSwipePreview) throws -> [CALayer] {
        try movingWorkspaces(preview).flatMap { tree($0) }
    }

    private func movingWorkspaces(_ preview: WorkspaceSwipePreview) throws -> [CALayer] {
        try [XCTUnwrap(preview.sourceLayer), XCTUnwrap(preview.destinationLayer)]
    }

    private func tree(_ layer: CALayer) -> [CALayer] {
        [layer] + ((layer.sublayers ?? []) + [layer.mask].compactMap(\.self)).flatMap { tree($0) }
    }

    private func showsContents(of wallpaper: CALayer, in layer: CALayer) -> Bool {
        layer.contents != nil && layer.contents as AnyObject? === wallpaper.contents as AnyObject?
    }

    private func item(_ id: Int) -> WorkspaceSwipePreview.Item {
        .init(
            handle: WindowHandle(id: WindowToken(pid: 123, windowId: id)),
            frame: CGRect(x: 20, y: 20, width: 120, height: 100)
        )
    }

    private func makeImage(_ color: CGColor) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: Int(frame.width), height: Int(frame.height), bitsPerComponent: 8,
            bytesPerRow: Int(frame.width) * 4, space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(color)
        context.fill(frame)
        return try XCTUnwrap(context.makeImage())
    }

    private var monitor: Monitor {
        Monitor(
            id: .init(displayId: 999), displayId: 999, frame: frame, visibleFrame: frame,
            hasNotch: false, backingScale: 1, name: "Static wallpaper test"
        )
    }
}
