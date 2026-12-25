// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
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
