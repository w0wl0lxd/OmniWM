// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics

struct CapturedIcon: Sendable {
    let image: CGImage
    let scale: CGFloat
}

struct MenuBarHost: Equatable, Sendable {
    let token: WindowToken
    let frame: CGRect
}

enum HiddenBarIconCaptureService {
    static let captureDeadline: Duration = .milliseconds(500)
    private static let menuBarLevel = Int(CGWindowLevelForKey(.mainMenuWindow))

    static func captureVisible(
        _ items: [ResolvedMenuBarItem],
        allowed: () -> Bool = { PrivacyAccess.allowsScreenCapture },
        displays: () -> [CGRect] = StatusItemSession.activeDisplays,
        host: (_ itemBounds: CGRect) -> MenuBarHost? = menuBarHost,
        picture: (WindowToken) async -> CGImage? = windowPicture
    ) async -> [MenuBarItemKey: CapturedIcon]? {
        guard !items.isEmpty else { return [:] }
        guard !Task.isCancelled, allowed(), !Task.isCancelled else { return nil }
        let partitioned = partitionItemsByDisplay(
            items,
            displays: displays().enumerated().map { (id: $0.offset, frame: $0.element) }
        )
        guard !partitioned.isEmpty else { return nil }
        var result: [MenuBarItemKey: CapturedIcon] = [:]
        for displayItems in partitioned.values {
            guard let icons = await captureMenuBarBand(displayItems, host: host, picture: picture) else {
                if !Task.isCancelled { FallbackFiringRecorder.shared.note(.capture, "hiddenBarVisibleCaptureFailed") }
                return nil
            }
            result.merge(icons) { _, new in new }
        }
        return result
    }

    static func captureVisible(
        _ items: [ResolvedMenuBarItem],
        timeout: Duration,
        operation: @escaping @Sendable ([ResolvedMenuBarItem]) async -> [MenuBarItemKey: CapturedIcon]? = {
            await captureVisible($0)
        },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async -> [MenuBarItemKey: CapturedIcon]? {
        guard !items.isEmpty else { return [:] }
        let state = RunLoopResumeState<[MenuBarItemKey: CapturedIcon]?>()
        let captureTask = Task {
            let icons = await operation(items)
            state.takeContinuation(orStore: .success(icons))?.resume(returning: icons)
        }
        let timeoutTask = Task {
            do {
                try await sleep(timeout)
            } catch {
                return
            }
            let continuation = state.takeContinuation(orStore: .success(nil))
            captureTask.cancel()
            continuation?.resume(returning: nil)
        }
        defer { timeoutTask.cancel() }

        return try? await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (
                continuation: CheckedContinuation<[MenuBarItemKey: CapturedIcon]?, any Error>
            ) in
                if let pendingResult = state.install(continuation) {
                    continuation.resume(with: pendingResult)
                }
            }
        } onCancel: {
            let continuation = state.takeContinuation(orStore: .failure(CancellationError()))
            captureTask.cancel()
            continuation?.resume(throwing: CancellationError())
        }
    }

    static func partitionItemsByDisplay<DisplayID: Hashable>(
        _ items: [ResolvedMenuBarItem],
        displays: [(id: DisplayID, frame: CGRect)]
    ) -> [DisplayID: [ResolvedMenuBarItem]] {
        var partitioned: [DisplayID: [ResolvedMenuBarItem]] = [:]
        for item in items where !item.bounds.isNull && item.bounds.width > 0 && item.bounds.height > 0 {
            guard let display = displays
                .map({ ($0.id, $0.frame.intersection(item.bounds)) })
                .filter({ !$0.1.isNull && !$0.1.isEmpty })
                .max(by: { $0.1.width * $0.1.height < $1.1.width * $1.1.height })?
                .0
            else { continue }
            partitioned[display, default: []].append(item)
        }
        return partitioned
    }

    private static func captureMenuBarBand(
        _ items: [ResolvedMenuBarItem],
        host: (CGRect) -> MenuBarHost?,
        picture: (WindowToken) async -> CGImage?
    ) async -> [MenuBarItemKey: CapturedIcon]? {
        let bounds = items.map(\.bounds)
        let union = bounds.reduce(CGRect.null) { $0.union($1) }
        guard !union.isNull, union.width > 0, union.height > 0,
              !Task.isCancelled, let host = host(union),
              !Task.isCancelled, let composite = await picture(host.token), !Task.isCancelled
        else { return nil }
        let scale = CGFloat(composite.width) / host.frame.width
        guard scale.isFinite, scale > 0 else { return nil }

        var result: [MenuBarItemKey: CapturedIcon] = [:]
        let rects = cropRects(bounds: bounds, union: host.frame, scale: scale)
        let imageBounds = CGRect(x: 0, y: 0, width: composite.width, height: composite.height)
        for (item, rect) in zip(items, rects) {
            guard !Task.isCancelled else { return nil }
            let rect = rect.intersection(imageBounds)
            guard !rect.isNull, !rect.isEmpty,
                  let cropped = isolatedCrop(composite, to: rect),
                  !isEffectivelyTransparent(cropped)
            else { continue }
            result[item.key] = CapturedIcon(image: cropped, scale: scale)
        }
        return result
    }

    static func isolatedCrop(_ image: CGImage, to rect: CGRect) -> CGImage? {
        guard let cropped = image.cropping(to: rect),
              let context = CGContext(
                  data: nil,
                  width: cropped.width,
                  height: cropped.height,
                  bitsPerComponent: 8,
                  bytesPerRow: cropped.width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(alpha: .premultipliedLast)
              )
        else { return nil }
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
        return context.makeImage()
    }

    static func windowPicture(of token: WindowToken) async -> CGImage? {
        try? await SkyLight.shared.windowPictureDeferred(for: token)
    }

    static func menuBarHost(containing itemBounds: CGRect) -> MenuBarHost? {
        guard let displayFrame = displayFrame(showing: itemBounds),
              let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as NSArray?
        else { return nil }
        var host: MenuBarHost?
        for case let window as NSDictionary in windows {
            guard let layer = window[kCGWindowLayer] as? Int, layer == menuBarLevel,
                  let windowId = window[kCGWindowNumber] as? Int, windowId > host?.token.windowId ?? 0,
                  let pid = window[kCGWindowOwnerPID] as? pid_t,
                  let bounds = window[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  isMenuBarHostingWindow(
                      bundleIdentifier: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                      layer: layer, frame: frame, displayFrame: displayFrame, itemBounds: itemBounds
                  )
            else { continue }
            host = MenuBarHost(token: WindowToken(pid: pid, windowId: windowId), frame: frame)
        }
        return host
    }

    private static func displayFrame(showing itemBounds: CGRect) -> CGRect? {
        func shownArea(_ display: CGRect) -> CGFloat {
            let shown = display.intersection(itemBounds)
            return shown.width * shown.height
        }
        return StatusItemSession.activeDisplays()
            .filter { $0.intersects(itemBounds) }
            .max { shownArea($0) < shownArea($1) }
    }

    static func isMenuBarHostingWindow(
        bundleIdentifier: @autoclosure () -> String?,
        layer: Int,
        frame: CGRect,
        displayFrame: CGRect,
        itemBounds: CGRect
    ) -> Bool {
        layer == menuBarLevel
            && frame.minX == displayFrame.minX
            && frame.minY == displayFrame.minY
            && frame.width == displayFrame.width
            && frame.height > 0
            && frame.height <= 48
            && frame.contains(itemBounds)
            && bundleIdentifier() == "com.apple.MenuBarAgent"
    }

    static func cropRects(bounds: [CGRect], union: CGRect, scale: CGFloat) -> [CGRect] {
        guard scale.isFinite, scale > 0, union.origin.x.isFinite, union.origin.y.isFinite else {
            return Array(repeating: .null, count: bounds.count)
        }
        return bounds.map { rect in
            guard rect.origin.x.isFinite, rect.origin.y.isFinite,
                  rect.size.hasFinitePositiveDimensions()
            else { return .null }
            return CGRect(
                x: (rect.origin.x - union.origin.x) * scale,
                y: (rect.origin.y - union.origin.y) * scale,
                width: rect.width * scale,
                height: rect.height * scale
            ).integral
        }
    }

    static func isEffectivelyTransparent(_ image: CGImage) -> Bool {
        guard image.width > 0, image.height > 0 else { return true }
        switch image.alphaInfo {
        case .none,
             .noneSkipFirst,
             .noneSkipLast:
            return false
        default:
            break
        }
        let maxDimension = 64
        let width = min(image.width, maxDimension)
        let height = min(image.height, maxDimension)
        var alphaPixels = [UInt8](repeating: 0, count: width * height)
        var didRender = false
        alphaPixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: nil,
                bitmapInfo: CGBitmapInfo(alpha: .alphaOnly)
            ) else { return }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            didRender = true
        }
        guard didRender else { return false }
        return !alphaPixels.contains { $0 != 0 }
    }
}
