// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

@MainActor
final class NiriPictureStreamSession {
    struct Request: Equatable {
        private static let maxPixelDimension = 16_384

        let token: WindowToken
        let pixelWidth: Int
        let pixelHeight: Int

        init(token: WindowToken, size: CGSize, scale: CGFloat) {
            self.token = token
            pixelWidth = Self.clampedPixelDimension(size.width, scale: scale)
            pixelHeight = Self.clampedPixelDimension(size.height, scale: scale)
        }

        private static func clampedPixelDimension(_ dimension: CGFloat, scale: CGFloat) -> Int {
            guard dimension.isFinite, scale.isFinite, dimension > 0, scale > 0 else { return 1 }
            let scaled = ceil(dimension * scale)
            guard scaled.isFinite else { return maxPixelDimension }
            let bounded = min(max(scaled, 1), CGFloat(maxPixelDimension))
            return Int(exactly: bounded) ?? maxPixelDimension
        }
    }

    typealias MakeStream = @MainActor (Request, OverviewPreviewStream) -> (any OverviewPreviewStreamControl)?

    enum Phase {
        case ready
        case starting
        case running
        case failed
        case stopped
    }

    let request: Request
    var phase: Phase = .ready
    var output: OverviewPreviewStream?
    var startTask: Task<Void, Never>?
    var control: (any OverviewPreviewStreamControl)?

    init(request: Request) {
        self.request = request
    }

    func stop(failed: Bool = false) {
        phase = failed ? .failed : .stopped
        output?.invalidate()
        startTask?.cancel()
        startTask = nil
        control?.stop()
        control = nil
    }

    static func makeNative(
        _ request: Request, output: OverviewPreviewStream
    ) -> (any OverviewPreviewStreamControl)? {
        guard ScreenCapturePermissionMonitor.shared.isGranted else { return nil }
        return OverviewNativePreviewStream(
            token: request.token, pixelWidth: request.pixelWidth, pixelHeight: request.pixelHeight, output: output
        )
    }
}

extension NiriEdgePictures.Picture {
    func acceptStill(_ image: CGImage?) {
        guard content?.preview == nil, let image else { return }
        content = .image(image)
    }
}
