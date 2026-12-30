// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import QuartzCore

@MainActor
enum WorkspaceSwipeShadow {
    static let cornerRadius = WindowCornerRadii.systemDefault.topLeft
    static let margin: CGFloat = 32

    private static let opacity: CGFloat = 0.22
    private static let blur: CGFloat = 20
    private static let drop: CGFloat = 3
    private static let stretch: CGFloat = 2
    private static var images: [CGFloat: CGImage] = [:]

    private static var cap: CGFloat {
        2 * margin + cornerRadius
    }

    static func makeLayer(around frame: CGRect, scale: CGFloat) -> CALayer {
        let layer = CALayer()
        layer.frame = frame.insetBy(dx: -margin, dy: -margin)
        layer.contentsScale = scale
        layer.contents = image(scale: scale)
        let side = 2 * cap + stretch
        layer.contentsCenter = CGRect(
            x: cap / side, y: cap / side, width: stretch / side, height: stretch / side
        )
        return layer
    }

    static func image(scale: CGFloat) -> CGImage? {
        guard scale.isFinite, scale > 0 else { return nil }
        if let image = images[scale] { return image }
        let side = 2 * cap + stretch
        guard let pixels = Int(exactly: (side * scale).rounded()), pixels > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
                  data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let body = CGPath(
            roundedRect: bounds.insetBy(dx: margin, dy: margin),
            cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil
        )
        context.scaleBy(x: scale, y: scale)
        context.addRect(bounds)
        context.addPath(body)
        context.clip(using: .evenOdd)
        context.setShadow(
            offset: CGSize(width: 0, height: -drop * scale), blur: blur * scale,
            color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: opacity)
        )
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.addPath(body)
        context.fillPath()
        let image = context.makeImage()
        images[scale] = image
        return image
    }
}
