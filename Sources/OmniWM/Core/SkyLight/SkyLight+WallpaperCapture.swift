// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

extension SkyLight {
    private static let wallpaperCaptureOptions: UInt32 = (1 << 11) | (1 << 9) | (1 << 19)
    // Bit 8 asks for the best resolution, as in SkyLight+Corners.swift. Bit 9 asks for one pixel per point.
    private static let nativePixelDesktopCaptureOptions: UInt32 = (1 << 11) | (1 << 8) | (1 << 19)

    func captureWallpaper(in frame: CGRect) -> CGImage? {
        guard frame.size.hasFinitePositiveDimensions() else { return nil }
        return captureOnScreenWindows(options: Self.wallpaperCaptureOptions) { windows, capture in
            Self.captureWallpaper(in: windows, frame: frame, capture: capture)
        }
    }

    func captureDesktop(in frame: CGRect) -> CGImage? {
        guard frame.size.hasFinitePositiveDimensions() else { return nil }
        return captureOnScreenWindows(options: Self.nativePixelDesktopCaptureOptions) { windows, capture in
            Self.captureDesktop(in: windows, frame: frame, capture: capture)
        }
    }

    private func captureOnScreenWindows(
        options: UInt32, _ body: ([[String: Any]], (UInt32) -> CGImage?) -> CGImage?
    ) -> CGImage? {
        let cid = getMainConnectionID()
        guard cid != 0,
              let capture = surfaces.captureWindowList,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        return body(windows) { id in
            var windowId = id
            guard let images = capture(cid, &windowId, 1, options)?
                .takeRetainedValue() else { return nil }
            return Self.firstCapturedImage(in: images)
        }
    }

    private nonisolated static var wallpaperLevels: Range<CGWindowLevel> {
        (CGWindowLevelForKey(.desktopWindow) - 1) ..< CGWindowLevelForKey(.desktopIconWindow)
    }

    // Finder draws the desktop at the icon level. Notification Center puts desktop widgets two levels above it.
    private nonisolated static var desktopItemLevels: ClosedRange<CGWindowLevel> {
        CGWindowLevelForKey(.desktopIconWindow) ... CGWindowLevelForKey(.desktopIconWindow) + 2
    }

    nonisolated static func isWallpaperLevel(_ level: Int) -> Bool {
        CGWindowLevel(exactly: level).map { wallpaperLevels.contains($0) } ?? false
    }

    nonisolated static func isDesktopLevel(_ level: Int) -> Bool {
        isWallpaperLevel(level) || CGWindowLevel(exactly: level).map { desktopItemLevels.contains($0) } ?? false
    }

    static func wallpaperWindow(in windows: [[String: Any]], frame: CGRect) -> (id: UInt32, frame: CGRect)? {
        wallpaperWindows(in: windows, frame: frame).first
    }

    static func captureWallpaper(
        in windows: [[String: Any]],
        frame: CGRect,
        capture: (UInt32) -> CGImage?
    ) -> CGImage? {
        guard frame.size.hasFinitePositiveDimensions() else { return nil }
        for wallpaper in wallpaperWindows(in: windows, frame: frame) {
            guard let image = capture(wallpaper.id), let cropped = crop(image, from: wallpaper.frame, to: frame),
                  hasVisibleWallpaperContent(cropped) else { continue }
            return cropped
        }
        return nil
    }

    private static func wallpaperWindows(in windows: [[String: Any]], frame: CGRect) -> some Collection<(
        id: UInt32,
        frame: CGRect
    )> {
        let levels = wallpaperLevels
        return windows.lazy.compactMap { window in
            visibleWindow(window, levels: levels).flatMap { $0.frame.contains(frame) ? $0 : nil }
        }
    }

    static func captureDesktop(
        in windows: [[String: Any]],
        frame: CGRect,
        capture: (UInt32) -> CGImage?
    ) -> CGImage? {
        guard frame.size.hasFinitePositiveDimensions(),
              let wallpaper = captureWallpaper(in: windows, frame: frame, capture: capture)
        else { return nil }
        let itemsBackToFront = windows.reversed().compactMap { window in
            visibleWindow(window, levels: desktopItemLevels).flatMap { $0.frame.intersects(frame) ? $0 : nil }
        }
        guard !itemsBackToFront.isEmpty, let context = CGContext(
            data: nil, width: wallpaper.width, height: wallpaper.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: wallpaper.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return wallpaper }
        let scale = CGFloat(wallpaper.width) / frame.width
        let height = CGFloat(wallpaper.height)
        context.draw(wallpaper, in: CGRect(x: 0, y: 0, width: CGFloat(wallpaper.width), height: height))
        for item in itemsBackToFront {
            guard let image = capture(item.id), covers(image, item.frame) else { continue }
            context.draw(image, in: CGRect(
                x: (item.frame.minX - frame.minX) * scale, y: height - (item.frame.maxY - frame.minY) * scale,
                width: item.frame.width * scale, height: item.frame.height * scale
            ))
        }
        return context.makeImage() ?? wallpaper
    }

    private static func visibleWindow(
        _ window: [String: Any], levels: some RangeExpression<CGWindowLevel>
    ) -> (id: UInt32, frame: CGRect)? {
        guard let level = window[kCGWindowLayer as String] as? Int32,
              levels.contains(level),
              hasPositiveAlphaIfPresent(window),
              let bounds = window[kCGWindowBounds as String] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              let id = window[kCGWindowNumber as String] as? UInt32
        else { return nil }
        return (id, frame)
    }

    static func isOpaqueEverywhere(_ image: CGImage) -> Bool {
        let opaqueAlphaLimit: UInt8 = 250
        return sampleAlpha(of: image) { $0.allSatisfy { $0 >= opaqueAlphaLimit } }
    }

    private static func hasVisibleWallpaperContent(_ image: CGImage) -> Bool {
        let transparentAlphaLimit: UInt8 = 5
        return sampleAlpha(of: image) { $0.contains { $0 > transparentAlphaLimit } }
    }

    private static func sampleAlpha(
        of image: CGImage, _ matches: (UnsafeMutableBufferPointer<UInt8>) -> Bool
    ) -> Bool {
        switch image.alphaInfo {
        case .none,
             .noneSkipFirst,
             .noneSkipLast: return true
        default: break
        }
        let side = 8
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: side * side) { alpha in
            alpha.initialize(repeating: 0)
            guard let context = CGContext(
                data: alpha.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                space: nil, bitmapInfo: CGBitmapInfo(alpha: .alphaOnly)
            ) else { return true }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return matches(alpha)
        }
    }

    private static func hasPositiveAlphaIfPresent(_ window: [String: Any]) -> Bool {
        guard let alphaValue = window[kCGWindowAlpha as String] else { return true }
        guard let alpha = (alphaValue as? NSNumber)?.doubleValue else { return false }
        return alpha.isFinite && alpha > 0
    }

    static func crop(_ image: CGImage, from windowFrame: CGRect, to frame: CGRect) -> CGImage? {
        if windowFrame == frame { return image }
        guard covers(image, windowFrame) else {
            return covers(image, frame) ? image : nil
        }
        let scale = CGFloat(image.width) / windowFrame.width
        let rect = CGRect(
            x: ((frame.minX - windowFrame.minX) * scale).rounded(),
            y: ((frame.minY - windowFrame.minY) * scale).rounded(),
            width: (frame.width * scale).rounded(),
            height: (frame.height * scale).rounded()
        )
        return image.cropping(to: rect)
    }

    private static func covers(_ image: CGImage, _ rect: CGRect) -> Bool {
        guard rect.width > 0 else { return false }
        let scale = CGFloat(image.width) / rect.width
        return scale >= 1 && abs(scale - scale.rounded()) < 0.01
            && Int((rect.height * scale).rounded()) == image.height
    }

    nonisolated static func firstCapturedImage(in images: CFArray) -> CGImage? {
        guard CFArrayGetCount(images) == 1,
              let pointer = CFArrayGetValueAtIndex(images, 0)
        else { return nil }
        let value = Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue()
        guard CFGetTypeID(value) == CGImage.typeID else { return nil }
        return unsafeDowncast(value, to: CGImage.self)
    }
}
