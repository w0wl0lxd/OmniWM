// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Accelerate
import QuartzCore

@MainActor
struct WorkspaceSwipeGlass {
    private static let blurRadius: CGFloat = 32
    private static let pointsPerPixel: CGFloat = 8

    let image: CGImage
    let displayFrame: CGRect

    func makeLayer(behind window: CGRect, in area: CGRect) -> CALayer {
        let layer = CALayer()
        Self.shape(layer, as: window, in: area)
        layer.masksToBounds = true
        layer.preferredDynamicRange = .standard
        layer.contentsGravity = .resize
        layer.contents = image
        layer.contentsRect = CGRect(
            x: (window.minX - displayFrame.minX) / displayFrame.width,
            y: (window.minY - displayFrame.minY) / displayFrame.height,
            width: window.width / displayFrame.width,
            height: window.height / displayFrame.height
        )
        return layer
    }

    static func makeSilhouette(of windows: [CGRect], in area: CGRect) -> CALayer {
        let silhouette = CALayer()
        silhouette.frame = CGRect(origin: .zero, size: area.size)
        for window in windows {
            let body = CALayer()
            shape(body, as: window, in: area)
            body.backgroundColor = CGColor(gray: 0, alpha: 1)
            silhouette.addSublayer(body)
        }
        return silhouette
    }

    static func blurred(_ wallpaper: CGImage, displaySize: CGSize) -> CGImage? {
        let width = Int((displaySize.width / pointsPerPixel).rounded(.up))
        let height = Int((displaySize.height / pointsPerPixel).rounded(.up))
        guard width > 0, height > 0,
              let source = makeContext(width: width, height: height),
              let result = makeContext(width: width, height: height)
        else { return nil }
        let size = CGSize(width: wallpaper.width, height: wallpaper.height)
        let fill = max(CGFloat(width) / size.width, CGFloat(height) / size.height)
        let filled = CGSize(width: size.width * fill, height: size.height * fill)
        source.interpolationQuality = .medium
        source.draw(wallpaper, in: CGRect(
            x: (CGFloat(width) - filled.width) / 2, y: (CGFloat(height) - filled.height) / 2,
            width: filled.width, height: filled.height
        ))
        guard var input = buffer(of: source), var output = buffer(of: result) else { return nil }
        let halfWidth = (blurRadius / pointsPerPixel * CGFloat(6).squareRoot()).rounded()
        let kernel = UInt32(2 * halfWidth - 1)
        let status = vImageTentConvolve_ARGB8888(
            &input, &output, nil, 0, 0, kernel, kernel, nil, vImage_Flags(kvImageEdgeExtend)
        )
        return status == kvImageNoError ? result.makeImage() : nil
    }

    private static func shape(_ layer: CALayer, as window: CGRect, in area: CGRect) {
        layer.frame = window.offsetBy(dx: -area.minX, dy: -area.minY)
        layer.cornerRadius = min(WorkspaceSwipeShadow.cornerRadius, min(window.width, window.height) / 2)
    }

    private static func buffer(of context: CGContext) -> vImage_Buffer? {
        context.data.map {
            vImage_Buffer(
                data: $0, height: vImagePixelCount(context.height), width: vImagePixelCount(context.width),
                rowBytes: context.bytesPerRow
            )
        }
    }

    private static func makeContext(width: Int, height: Int) -> CGContext? {
        CGColorSpace(name: CGColorSpace.sRGB).flatMap {
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: $0, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        }
    }
}
