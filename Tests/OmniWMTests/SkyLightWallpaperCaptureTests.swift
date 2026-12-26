// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class SkyLightWallpaperCaptureTests: XCTestCase {
    private let screenFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private var wallpaperLayer: Int32 {
        CGWindowLevelForKey(.desktopWindow) - 1
    }

    private var desktopLayer: Int32 {
        CGWindowLevelForKey(.desktopWindow)
    }

    func testWallpaperWindowSkipsInvisibleDesktopOverlayToSelectSystemWallpaper() {
        let invisibleOverlay = makeWindow(id: 10, layer: desktopLayer, frame: screenFrame, alpha: 0)
        let wallpaper = makeWindow(id: 20, layer: wallpaperLayer, frame: screenFrame, alpha: 1)

        let selected = SkyLight.wallpaperWindow(in: [invisibleOverlay, wallpaper], frame: screenFrame)
        XCTAssertEqual(selected?.id, 20)
        XCTAssertEqual(selected?.frame, screenFrame)
        XCTAssertEqual(probedWindow(in: [invisibleOverlay, wallpaper]), .system)
    }

    func testVisibleLiveWallpaperAboveDesktopRemainsFrontmostMatch() {
        let liveWallpaper = makeWindow(id: 10, layer: desktopLayer + 1, frame: screenFrame, alpha: 1)
        let wallpaper = makeWindow(id: 20, layer: wallpaperLayer, frame: screenFrame, alpha: 1)

        let selected = SkyLight.wallpaperWindow(in: [liveWallpaper, wallpaper], frame: screenFrame)
        XCTAssertEqual(selected?.id, 10)
        XCTAssertEqual(selected?.frame, screenFrame)
        XCTAssertEqual(probedWindow(in: [liveWallpaper, wallpaper]), .other)
    }

    func testWallpaperWindowSkipsNonPositiveAndNonFiniteAlphaWindows() {
        let invisibleWallpaper = makeWindow(id: 11, layer: wallpaperLayer, frame: screenFrame, alpha: 0)
        let negativeAlphaOverlay = makeWindow(id: 12, layer: desktopLayer, frame: screenFrame, alpha: -0.5)
        let nanAlphaOverlay = makeWindow(id: 13, layer: desktopLayer, frame: screenFrame, alpha: .nan)
        let visibleDesktop = makeWindow(id: 14, layer: desktopLayer, frame: screenFrame, alpha: 1)

        let selected = SkyLight.wallpaperWindow(
            in: [invisibleWallpaper, negativeAlphaOverlay, nanAlphaOverlay, visibleDesktop],
            frame: screenFrame
        )
        XCTAssertEqual(selected?.id, 14)
        XCTAssertEqual(selected?.frame, screenFrame)
    }

    func testWallpaperWindowAcceptsWindowsWithoutAlphaKey() {
        let wallpaper = makeWindow(id: 30, layer: wallpaperLayer, frame: screenFrame, alpha: nil)

        let selected = SkyLight.wallpaperWindow(in: [wallpaper], frame: screenFrame)
        XCTAssertEqual(selected?.id, 30)
    }

    func testDesktopLevelsIncludeWidgetsAndExcludeTheBackstopAndAppWindows() {
        let icons = Int(CGWindowLevelForKey(.desktopIconWindow))
        for level in [Int(wallpaperLayer), Int(desktopLayer), Int(desktopLayer) + 1, icons, icons + 1, icons + 2] {
            XCTAssertTrue(SkyLight.isDesktopLevel(level), "\(level)")
        }
        for level in [Int(wallpaperLayer) - 1, icons + 3, 0, 3, Int.max, Int.min] {
            XCTAssertFalse(SkyLight.isDesktopLevel(level), "\(level)")
        }
        XCTAssertTrue(SkyLight.isWallpaperLevel(Int(wallpaperLayer)))
        XCTAssertFalse(SkyLight.isWallpaperLevel(icons))
        XCTAssertFalse(SkyLight.isWallpaperLevel(icons + 2))
    }

    func testDesktopImageDrawsWidgetsOverTheWallpaperAtNativePixels() throws {
        let icons = CGWindowLevelForKey(.desktopIconWindow)
        let frame = CGRect(x: 100, y: 50, width: 20, height: 10)
        let widgetFrame = CGRect(x: 102, y: 51, width: 4, height: 3)
        let windows = [
            makeWindow(id: 1, layer: 0, frame: frame, alpha: 1),
            makeWindow(id: 2, layer: icons + 2, frame: widgetFrame, alpha: 1),
            makeWindow(id: 3, layer: icons + 2, frame: widgetFrame.offsetBy(dx: 100, dy: 0), alpha: 1),
            makeWindow(id: 4, layer: icons, frame: frame, alpha: 1),
            makeWindow(id: 5, layer: wallpaperLayer, frame: frame, alpha: 1)
        ]
        let red = try deviceColor(1, 0, 0, 1)
        let blue = try deviceColor(0, 0, 1, 1)
        let widget = try makeImage(width: 8, height: 6, color: red)
        let icon = try makeImage(width: 40, height: 20, color: deviceColor(0, 0, 0, 0))
        let wallpaper = try makeImage(width: 40, height: 20, color: blue)
        var captured: [UInt32] = []
        let image = try XCTUnwrap(SkyLight.captureDesktop(in: windows, frame: frame) { id in
            captured.append(id)
            return [2: widget, 4: icon, 5: wallpaper][id]
        })

        XCTAssertEqual(captured, [5, 4, 2])
        XCTAssertEqual(image.width, 40)
        XCTAssertEqual(image.height, 20)
        let pixels = try rgba(image)
        for (x, y, isWidget) in [
            (0, 0, false), (3, 2, false), (4, 1, false), (4, 2, true), (11, 7, true), (12, 7, false), (11, 8, false),
            (39, 19, false)
        ] {
            let offset = (y * 40 + x) * 4
            XCTAssertEqual(pixels[offset], isWidget ? 255 : 0, "red at \(x),\(y)")
            XCTAssertEqual(pixels[offset + 2], isWidget ? 0 : 255, "blue at \(x),\(y)")
            XCTAssertEqual(pixels[offset + 3], 255)
        }
    }

    func testDesktopImageNeedsAWallpaperAndSkipsItemsItCannotScale() throws {
        let icons = CGWindowLevelForKey(.desktopIconWindow)
        let frame = CGRect(x: 0, y: 0, width: 20, height: 10)
        let wallpaperWindow = makeWindow(id: 5, layer: wallpaperLayer, frame: frame, alpha: 1)
        let widgetWindow = makeWindow(id: 2, layer: icons + 2, frame: frame.insetBy(dx: 4, dy: 2), alpha: 1)
        let color = try deviceColor(0, 0, 1, 1)
        let wallpaper = try makeImage(width: 40, height: 20, color: color)
        XCTAssertNil(SkyLight.captureDesktop(in: [widgetWindow], frame: frame) { _ in wallpaper })
        XCTAssertTrue(SkyLight.captureDesktop(in: [wallpaperWindow], frame: frame) { _ in wallpaper } === wallpaper)

        let odd = try makeImage(width: 5, height: 5, color: deviceColor(1, 0, 0, 1))
        let image = try XCTUnwrap(SkyLight.captureDesktop(in: [widgetWindow, wallpaperWindow], frame: frame) { id in
            id == 5 ? wallpaper : odd
        })
        let center = (10 * 40 + 20) * 4
        XCTAssertEqual(try rgba(image)[center], 0)
        XCTAssertEqual(try rgba(image)[center + 2], 255)
    }

    func testOpaqueCheckRejectsAPictureWithoutWallpaper() throws {
        let opaque = try makeImage(width: 32, height: 32, color: deviceColor(0, 0, 0, 1))
        XCTAssertTrue(SkyLight.isOpaqueEverywhere(opaque))
        let context = try makeContext(width: 32, height: 32)
        try context.setFillColor(deviceColor(1, 0, 0, 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        XCTAssertFalse(SkyLight.isOpaqueEverywhere(try XCTUnwrap(context.makeImage())))
    }

    private func deviceColor(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat) throws -> CGColor {
        try XCTUnwrap(CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [red, green, blue, alpha]))
    }

    private func makeContext(width: Int, height: Int) throws -> CGContext {
        try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
    }

    private func makeImage(width: Int, height: Int, color: CGColor) throws -> CGImage {
        let context = try makeContext(width: width, height: height)
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func rgba(_ image: CGImage) throws -> [UInt8] {
        let context = try makeContext(width: image.width, height: image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: image.width * image.height * 4))
    }

    private func probedWindow(in windows: [[String: Any]]) -> ShellWallpaperPalette.WallpaperWindow {
        ShellWallpaperPalette.stillProbe(
            for: 999, frame: screenFrame, windows: { windows },
            location: { _ in nil }
        ).window
    }

    private func makeWindow(
        id: UInt32,
        layer: Int32,
        frame: CGRect,
        alpha: Double?
    ) -> [String: Any] {
        var entry: [String: Any] = [
            kCGWindowNumber as String: id,
            kCGWindowLayer as String: layer,
            kCGWindowBounds as String: frame.dictionaryRepresentation
        ]
        if let alpha {
            entry[kCGWindowAlpha as String] = alpha
        }
        return entry
    }
}
