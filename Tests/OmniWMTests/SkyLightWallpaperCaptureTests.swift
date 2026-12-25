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
