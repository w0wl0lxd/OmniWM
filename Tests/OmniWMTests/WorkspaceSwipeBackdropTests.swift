// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class WorkspaceSwipeBackdropTests: XCTestCase {
    func testNativeBlackCaptureTakesPrecedenceOverValidWallpaperFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(NSBitmapImageRep(cgImage: makeImage()).representation(using: .png, properties: [:]))
            .write(to: url)
        let wallpaper = OverviewWallpaperCache()
        wallpaper.desktopImageURL = { _ in url }
        let black = try makeImage(color: CGColor(gray: 0, alpha: 1))
        wallpaper.captureWallpaper = { _ in black }
        let backdrop = WorkspaceSwipeBackdrop(wallpaperCache: wallpaper)

        let image = try XCTUnwrap(backdrop.image(for: monitor))
        let pixel = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(pixel.redComponent, 0)
        XCTAssertEqual(pixel.greenComponent, 0)
        XCTAssertEqual(pixel.blueComponent, 0)
        XCTAssertEqual(pixel.alphaComponent, 1)
    }

    func testMissingWallpaperFileUsesAndCachesRealDesktopImage() throws {
        let wallpaper = OverviewWallpaperCache()
        wallpaper.desktopImageURL = { _ in URL(fileURLWithPath: "/nonexistent/swipe-wallpaper.png") }
        let image = try makeImage()
        var captures = 0
        wallpaper.captureWallpaper = { _ in
            captures += 1
            return image
        }
        let backdrop = WorkspaceSwipeBackdrop(wallpaperCache: wallpaper)

        XCTAssertTrue(backdrop.image(for: monitor) === image)
        XCTAssertTrue(backdrop.image(for: monitor) === image)
        XCTAssertEqual(captures, 1)
    }

    func testDefaultBackdropUsesPureSkyLightCacheWithoutSchedulingProvisionalRefresh() async throws {
        @MainActor
        final class Probe {
            var captures = 0
            var sleeps: [Duration] = []
        }

        let defaultBackdrop = WorkspaceSwipeBackdrop()
        defaultBackdrop.release()

        let image = try makeImage()
        let probe = Probe()
        let cache = OverviewWallpaperCache(captureWallpaper: { _ in
            probe.captures += 1
            return image
        })
        let backdrop = WorkspaceSwipeBackdrop(
            wallpaperCache: cache,
            sleep: { delay in
                probe.sleeps.append(delay)
            }
        )
        defer { backdrop.release() }

        XCTAssertTrue(backdrop.image(for: monitor) === image)
        XCTAssertTrue(backdrop.hasImage(for: monitor))
        XCTAssertTrue(backdrop.cachedImage(for: monitor) === image)
        for _ in 0 ..< 50 { await Task.yield() }

        XCTAssertEqual(probe.captures, 1)
        XCTAssertEqual(probe.sleeps, [])
    }

    func testExpiredImageIsServedWithoutCapturingAndSchedulesOneRefresh() async throws {
        let rig = try DesktopRig(cold: makeImage(), refreshed: makeImage())
        let cold = try XCTUnwrap(rig.backdrop.image(for: monitor))
        await rig.runScheduledRefreshes()
        let first = try XCTUnwrap(rig.backdrop.image(for: monitor))
        XCTAssertFalse(first === cold)
        XCTAssertEqual(rig.coldCaptures, 1)
        XCTAssertEqual(rig.requests.count, 1)

        rig.now += WorkspaceSwipeBackdrop.maxCacheAge - 1
        rig.sleeps.removeAll()
        XCTAssertTrue(rig.backdrop.image(for: monitor) === first)
        await rig.settle()
        XCTAssertEqual(rig.sleeps, [])

        rig.now += 1
        let second = try makeImage()
        rig.refreshed = second
        XCTAssertTrue(rig.backdrop.hasImage(for: monitor))
        XCTAssertTrue(rig.backdrop.image(for: monitor) === first)
        await rig.settle()
        XCTAssertEqual(rig.sleeps, [WorkspaceSwipeBackdrop.idleDelay])
        XCTAssertTrue(rig.backdrop.image(for: monitor) === first)
        XCTAssertTrue(rig.backdrop.cachedImage(for: monitor) === first)
        XCTAssertEqual(rig.requests.count, 1)

        await rig.runScheduledRefreshes()
        XCTAssertEqual(rig.coldCaptures, 1, "An expired image must not be captured again on the key path")
        XCTAssertEqual(rig.requests.count, 2, "One expiry must lead to exactly one refresh")
        XCTAssertTrue(rig.backdrop.image(for: monitor) === second)
    }

    func testRetinaDisplayRequestsAndKeepsNativePixels() async throws {
        let display = makeMonitor(size: CGSize(width: 1728, height: 1117), scale: 2)
        let native = try makeImage(width: 3456, height: 2234)
        let rig = try DesktopRig(cold: native, refreshed: makeImage(width: 3456, height: 2234))
        XCTAssertTrue(rig.backdrop.image(for: display) === native, "A native capture must not be reduced")

        await rig.runScheduledRefreshes()
        let request = try XCTUnwrap(rig.requests.first)
        XCTAssertEqual(request.pixelWidth, 3456)
        XCTAssertEqual(request.pixelHeight, 2234)
        let refreshed = try XCTUnwrap(rig.backdrop.cachedImage(for: display))
        XCTAssertFalse(refreshed === native)
        XCTAssertGreaterThanOrEqual(refreshed.width, 3456)
    }

    func testRefreshBelowNativePixelsKeepsTheCurrentImage() async throws {
        let display = makeMonitor(size: CGSize(width: 4, height: 3), scale: 2)
        let native = try makeImage(width: 8, height: 6)
        let rig = try DesktopRig(cold: native, refreshed: makeImage(width: 4, height: 3))
        XCTAssertTrue(rig.backdrop.image(for: display) === native)
        await rig.runScheduledRefreshes()
        XCTAssertEqual(rig.requests.count, 1)
        XCTAssertTrue(rig.backdrop.cachedImage(for: display) === native)
    }

    func testFailedCaptureKeepsTheLastGoodImageAndRetriesWithoutTheWallpaperFile() async throws {
        let good = try makeImage()
        let rig = try DesktopRig(cold: makeImage(), refreshed: good)
        _ = rig.backdrop.image(for: monitor)
        await rig.runScheduledRefreshes()
        XCTAssertTrue(rig.backdrop.image(for: monitor) === good)

        rig.cold = nil
        rig.refreshed = nil
        let firings = FallbackFiringRecorder.shared.count(.capture, WorkspaceSwipeBackdrop.captureFallbackKey)
        rig.backdrop.clear()
        XCTAssertTrue(rig.backdrop.image(for: monitor) === good)
        XCTAssertTrue(rig.backdrop.image(for: monitor) === good)
        XCTAssertEqual(rig.coldCaptures, 2, "A failed capture must not be repeated on every read")
        XCTAssertNotNil(rig.backdrop.glass(for: monitor))
        await rig.runScheduledRefreshes()
        XCTAssertTrue(rig.backdrop.cachedImage(for: monitor) === good)
        XCTAssertEqual(rig.requests.count, 2)
        XCTAssertEqual(
            FallbackFiringRecorder.shared.count(.capture, WorkspaceSwipeBackdrop.captureFallbackKey), firings + 2
        )
        XCTAssertEqual(rig.fileLookups, 0)

        let recovered = try makeImage()
        rig.refreshed = recovered
        await rig.runScheduledRefreshes()
        XCTAssertTrue(rig.backdrop.cachedImage(for: monitor) === recovered)
        XCTAssertEqual(rig.fileLookups, 0)
    }

    func testFailedRefreshIsRetriedWithoutAReadUntilTheDelaysRunOut() async throws {
        let rig = try DesktopRig(cold: makeImage(), refreshed: nil)
        _ = rig.backdrop.image(for: monitor)
        await rig.settle()
        rig.sleeps.removeAll()
        for attempt in 1 ... WorkspaceSwipeBackdrop.retryDelays.count + 1 {
            await rig.runScheduledRefreshes()
            XCTAssertEqual(rig.requests.count, attempt)
        }
        XCTAssertEqual(rig.sleeps, WorkspaceSwipeBackdrop.retryDelays)
        await rig.runScheduledRefreshes()
        XCTAssertEqual(rig.requests.count, WorkspaceSwipeBackdrop.retryDelays.count + 1)
    }

    func testCachedImageNeverCapturesOnTheCallingPath() async throws {
        let refreshed = try makeImage()
        let rig = try DesktopRig(cold: makeImage(), refreshed: refreshed)
        XCTAssertNil(rig.backdrop.cachedImage(for: monitor))
        XCTAssertNil(rig.backdrop.cachedBlurredImage(for: monitor))
        XCTAssertEqual(rig.coldCaptures, 0)
        XCTAssertEqual(rig.requests.count, 0)
        await rig.runScheduledRefreshes()
        XCTAssertTrue(rig.backdrop.cachedImage(for: monitor) === refreshed)
        XCTAssertNotNil(rig.backdrop.cachedBlurredImage(for: monitor))
        XCTAssertEqual(rig.coldCaptures, 0)

        rig.backdrop.clear()
        XCTAssertTrue(rig.backdrop.cachedImage(for: monitor) === refreshed)
        XCTAssertFalse(rig.backdrop.hasImage(for: monitor))
        XCTAssertEqual(rig.coldCaptures, 0)
        await rig.runScheduledRefreshes()
        XCTAssertEqual(rig.requests.count, 2)
        XCTAssertTrue(rig.backdrop.hasImage(for: monitor))
    }

    func testUseOfTheImagePostponesAScheduledRefresh() async throws {
        let rig = try DesktopRig(cold: makeImage(), refreshed: makeImage())
        _ = rig.backdrop.image(for: monitor)
        await rig.runScheduledRefreshes()
        rig.sleeps.removeAll()

        rig.backdrop.refresh(for: monitor)
        await rig.settle()
        XCTAssertEqual(rig.sleeps, [WorkspaceSwipeBackdrop.settleDelay])
        _ = rig.backdrop.cachedImage(for: monitor)
        await rig.settle()
        XCTAssertEqual(rig.sleeps, [WorkspaceSwipeBackdrop.settleDelay, WorkspaceSwipeBackdrop.idleDelay])
        await rig.runScheduledRefreshes()
        XCTAssertEqual(rig.requests.count, 2, "The postponed refresh must run once")
    }

    func testUnlockSchedulesASecondRefreshAfterTheVideoSettles() async throws {
        let rig = try DesktopRig(cold: makeImage(), refreshed: makeImage())
        _ = rig.backdrop.image(for: monitor)
        await rig.runScheduledRefreshes()
        XCTAssertEqual(rig.requests.count, 1)
        rig.sleeps.removeAll()

        rig.backdrop.clear()
        rig.backdrop.refreshAfterSettling()
        await rig.settle()
        XCTAssertEqual(rig.sleeps, [WorkspaceSwipeBackdrop.settleDelay, WorkspaceSwipeBackdrop.videoSettleDelay])
        await rig.runScheduledRefreshes(after: WorkspaceSwipeBackdrop.settleDelay)
        XCTAssertEqual(rig.requests.count, 2)
        let settled = try makeImage()
        rig.refreshed = settled
        await rig.runScheduledRefreshes(after: WorkspaceSwipeBackdrop.videoSettleDelay)
        await rig.runScheduledRefreshes(after: WorkspaceSwipeBackdrop.settleDelay)
        XCTAssertEqual(rig.requests.count, 3)
        XCTAssertEqual(rig.coldCaptures, 1)
        XCTAssertTrue(rig.backdrop.cachedImage(for: monitor) === settled)
    }

    func testImageFollowsDisplaySizeAndScaleButNotItsPosition() async throws {
        let rig = try DesktopRig(cold: makeImage(width: 8, height: 6), refreshed: makeImage(width: 8, height: 6))
        let size = CGSize(width: 4, height: 3)
        _ = rig.backdrop.image(for: makeMonitor(size: size, scale: 2))
        let moved = makeMonitor(origin: CGPoint(x: -96, y: -1080), size: size, scale: 2)
        XCTAssertNotNil(rig.backdrop.cachedImage(for: moved))
        XCTAssertNil(rig.backdrop.cachedImage(for: makeMonitor(size: size, scale: 1)))
        XCTAssertNil(rig.backdrop.cachedImage(for: makeMonitor(size: CGSize(width: 8, height: 6), scale: 1)))
        XCTAssertEqual(rig.coldCaptures, 1)
        await rig.settle()
        rig.releaseSleeps()
    }

    func testReleaseDropsTheImageAndCancelsRefreshes() async throws {
        let rig = try DesktopRig(cold: makeImage(), refreshed: makeImage())
        _ = rig.backdrop.image(for: monitor)
        rig.backdrop.refreshAfterSettling()
        await rig.settle()
        rig.backdrop.release()
        await rig.runScheduledRefreshes()
        XCTAssertEqual(rig.requests.count, 0)
        XCTAssertFalse(rig.backdrop.hasImage(for: monitor))
    }

    func testMissingOrCroppedDesktopImageCannotBecomeBackdrop() throws {
        let missingCache = OverviewWallpaperCache()
        missingCache.desktopImageURL = { _ in nil }
        missingCache.captureWallpaper = { _ in nil }
        XCTAssertNil(WorkspaceSwipeBackdrop(wallpaperCache: missingCache).image(for: monitor))

        let croppedImage = try makeImage(width: 1)
        let croppedCache = OverviewWallpaperCache()
        croppedCache.desktopImageURL = { _ in nil }
        croppedCache.captureWallpaper = { _ in croppedImage }
        XCTAssertNil(WorkspaceSwipeBackdrop(wallpaperCache: croppedCache).image(for: monitor))
    }

    func testWallpaperSelectionExcludesBackstopOtherDisplaysAndAppWindows() throws {
        let frame = CGRect(x: 0, y: 0, width: 4, height: 3)
        let desktop = CGWindowLevelForKey(.desktopWindow)
        let wallpaperId: UInt32 = 4
        let windows = [
            window(1, level: desktop - 3, frame: frame),
            window(2, level: desktop - 1, frame: frame.offsetBy(dx: frame.width, dy: 0)),
            window(3, level: 0, frame: frame),
            window(wallpaperId, level: desktop - 1, frame: frame)
        ]
        let wallpaper = try makeImage()
        let captured = SkyLight.captureWallpaper(in: windows, frame: frame) { id in
            XCTAssertEqual(id, wallpaperId)
            return wallpaper
        }
        XCTAssertTrue(captured === wallpaper)
        XCTAssertNil(SkyLight.captureWallpaper(in: Array(windows.prefix(3)), frame: frame) { _ in wallpaper })
    }

    func testCaptureSkipsAnAlmostTransparentDesktopLayerAndKeepsAnOpaqueLiveWallpaper() throws {
        let frame = monitor.frame
        let desktop = CGWindowLevelForKey(.desktopWindow)
        let front: UInt32 = 1
        let back: UInt32 = 2
        let windows = [window(front, level: desktop + 1, frame: frame), window(back, level: desktop, frame: frame)]
        let transparent = try makeImage(color: CGColor(gray: 1, alpha: 0.01))
        let black = try makeImage(color: CGColor(gray: 0, alpha: 1))
        for (top, expected) in [(transparent, [front, back]), (black, [front])] {
            var captures: [UInt32] = []
            let image = SkyLight.captureWallpaper(in: windows, frame: frame) { id in
                captures.append(id)
                return id == front ? top : black
            }
            XCTAssertTrue(image === black)
            XCTAssertEqual(captures, expected)
        }
        XCTAssertNil(SkyLight.captureWallpaper(in: windows, frame: frame) { _ in transparent })
    }

    func testLiveWallpaperAboveTheDesktopIsPreferredAndCropped() throws {
        let frame = CGRect(x: 0, y: 0, width: 4, height: 3)
        let live = frame.insetBy(dx: -1, dy: -1)
        let desktop = CGWindowLevelForKey(.desktopWindow)
        let icons = CGWindowLevelForKey(.desktopIconWindow)
        let liveId: UInt32 = 2
        let windows = [
            window(1, level: icons, frame: frame),
            window(liveId, level: desktop + 1, frame: live),
            window(3, level: desktop - 1, frame: frame)
        ]
        let image = try makeImage(width: 12, height: 10)
        let pixelsPerPoint = CGFloat(image.width) / live.width
        let croppedWidth = Int(frame.width * pixelsPerPoint)
        let croppedHeight = Int(frame.height * pixelsPerPoint)
        let captured = SkyLight.captureWallpaper(in: windows, frame: frame) { id in
            XCTAssertEqual(id, liveId)
            return image
        }
        let cropped = try XCTUnwrap(captured)
        XCTAssertEqual(cropped.width, croppedWidth)
        XCTAssertEqual(cropped.height, croppedHeight)
        XCTAssertTrue(SkyLight.crop(image, from: frame, to: frame) === image)

        let fractional = CGRect(origin: CGPoint(x: -0.25, y: -0.25), size: live.size)
        let offset = try XCTUnwrap(SkyLight.crop(image, from: fractional, to: frame))
        XCTAssertEqual(offset.width, croppedWidth)
        XCTAssertEqual(offset.height, croppedHeight)

        let clipped = try makeImage(width: croppedWidth, height: croppedHeight)
        XCTAssertTrue(SkyLight.crop(clipped, from: live, to: frame) === clipped)
        XCTAssertNil(SkyLight.crop(
            try makeImage(width: croppedWidth - 1, height: croppedHeight),
            from: live,
            to: frame
        ))
    }

    func testFullWindowCaptureIsCroppedWhenDisplayHasSameAspectRatio() throws {
        for scale in [1, 2] {
            let image = try makeCoordinateImage(width: 8 * scale, height: 6 * scale)
            let source = NSBitmapImageRep(cgImage: image)
            for origin in [CGPoint.zero, CGPoint(x: -8, y: 11)] {
                let windowFrame = CGRect(origin: origin, size: CGSize(width: 8, height: 6))
                let frame = CGRect(x: origin.x + 2, y: origin.y + 1, width: 4, height: 3)

                let cropped = try XCTUnwrap(SkyLight.crop(image, from: windowFrame, to: frame))

                XCTAssertEqual(cropped.width, 4 * scale)
                XCTAssertEqual(cropped.height, 3 * scale)
                let pixels = NSBitmapImageRep(cgImage: cropped)
                for (x, y) in [(0, 0), (4 * scale - 1, 3 * scale - 1)] {
                    XCTAssertEqual(pixels.colorAt(x: x, y: y), source.colorAt(x: x + 2 * scale, y: y + scale))
                }
            }
        }
    }

    func testAlreadyClippedWallpaperCaptureKeepsItsScale() throws {
        let windowFrame = CGRect(x: -1, y: -1, width: 6, height: 5)
        let frame = CGRect(x: 0, y: 0, width: 4, height: 3)
        for scale in [1, 2] {
            let clipped = try makeImage(width: 4 * scale, height: 3 * scale)
            XCTAssertTrue(SkyLight.crop(clipped, from: windowFrame, to: frame) === clipped)
            let invalid = try makeImage(width: 4 * scale, height: 3 * scale + 1)
            XCTAssertNil(SkyLight.crop(invalid, from: windowFrame, to: frame))
        }
    }

    func testCaptureBridgeRejectsMalformedResultsAndRetainsImage() throws {
        XCTAssertNil(SkyLight.firstCapturedImage(in: [] as CFArray))
        XCTAssertNil(SkyLight.firstCapturedImage(in: ["not an image"] as CFArray))
        let image = try autoreleasepool {
            try XCTUnwrap(SkyLight.firstCapturedImage(in: [try makeImage()] as CFArray))
        }
        XCTAssertEqual(image.width, 4)
        XCTAssertEqual(image.height, 3)
    }

    private var monitor: Monitor {
        makeMonitor(size: CGSize(width: 4, height: 3), scale: 1)
    }

    private func makeMonitor(origin: CGPoint = .zero, size: CGSize, scale: CGFloat) -> Monitor {
        let frame = CGRect(origin: origin, size: size)
        return Monitor(
            id: .init(displayId: 999), displayId: 999, frame: frame, visibleFrame: frame,
            hasNotch: false, backingScale: scale, name: "Backdrop test"
        )
    }

    private func window(_ id: UInt32, level: Int32, frame: CGRect) -> [String: Any] {
        [
            kCGWindowNumber as String: id,
            kCGWindowLayer as String: level,
            kCGWindowBounds as String: frame.dictionaryRepresentation
        ]
    }

    private func makeCoordinateImage(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        for y in 0 ..< height {
            for x in 0 ..< width {
                context.setFillColor(CGColor(
                    red: CGFloat(x) / CGFloat(width), green: CGFloat(y) / CGFloat(height), blue: 0, alpha: 1
                ))
                context.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func makeImage(
        width: Int = 4,
        height: Int = 3,
        color: CGColor = CGColor(red: 1, green: 0, blue: 0, alpha: 1)
    ) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }
}

@MainActor
private final class DesktopRig {
    private struct Sleep {
        let delay: Duration
        let continuation: CheckedContinuation<Void, Never>
    }

    var cold: CGImage?
    var refreshed: CGImage?
    var now: TimeInterval = 10
    var sleeps: [Duration] = []
    private(set) var coldCaptures = 0
    private(set) var fileLookups = 0
    private(set) var requests: [WorkspaceSwipeBackdrop.CaptureRequest] = []
    private var waiting: [Sleep] = []
    private(set) lazy var backdrop: WorkspaceSwipeBackdrop = {
        let cache = OverviewWallpaperCache(captureWallpaper: { [unowned self] _ in
            coldCaptures += 1
            return cold
        })
        cache.desktopImageURL = { [unowned self] _ in
            fileLookups += 1
            return nil
        }
        return WorkspaceSwipeBackdrop(
            wallpaperCache: cache,
            captureDesktop: { [unowned self] request in
                requests.append(request)
                return refreshed
            },
            sleep: { [weak self] delay in
                guard let self else { throw CancellationError() }
                try await sleep(delay)
            },
            now: { [unowned self] in now }
        )
    }()

    init(cold: CGImage?, refreshed: CGImage?) {
        self.cold = cold
        self.refreshed = refreshed
    }

    func settle() async {
        for _ in 0 ..< 50 { await Task.yield() }
    }

    func releaseSleeps(after delay: Duration? = nil) {
        let released = waiting.filter { delay == nil || $0.delay == delay }
        waiting.removeAll { delay == nil || $0.delay == delay }
        for sleep in released { sleep.continuation.resume() }
    }

    func runScheduledRefreshes(after delay: Duration? = nil) async {
        await settle()
        releaseSleeps(after: delay)
        await settle()
    }

    private func sleep(_ delay: Duration) async throws {
        try Task.checkCancellation()
        sleeps.append(delay)
        await withCheckedContinuation { waiting.append(Sleep(delay: delay, continuation: $0)) }
    }
}
