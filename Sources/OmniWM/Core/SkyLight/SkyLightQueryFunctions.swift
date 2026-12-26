// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct SkyLightQueryFunctions {
    typealias GetOnScreenWindowListFunc = @convention(c) (
        Int32, Int32, Int32, UnsafeMutablePointer<CGWindowID>, UnsafeMutablePointer<Int32>
    ) -> CGError
    typealias WindowQueryWindowsFunc = @convention(c) (Int32, CFArray, UInt) -> Unmanaged<CFTypeRef>?
    typealias WindowQueryResultCopyWindowsFunc = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?
    typealias WindowIteratorGetCountFunc = @convention(c) (CFTypeRef) -> Int32
    typealias WindowIteratorAdvanceFunc = @convention(c) (CFTypeRef) -> Bool
    typealias WindowIteratorGetCornerRadiiFunc = @convention(c) (
        CFTypeRef,
        CFIndex
    ) -> Unmanaged<CFArray>?
    typealias WindowIteratorGetBoundsFunc = @convention(c) (CFTypeRef) -> CGRect
    typealias WindowIteratorGetWindowIDFunc = @convention(c) (CFTypeRef) -> UInt32
    typealias WindowIteratorGetPIDFunc = @convention(c) (CFTypeRef) -> Int32
    typealias WindowIteratorGetLevelFunc = @convention(c) (CFTypeRef) -> Int32
    typealias WindowIteratorGetTagsFunc = @convention(c) (CFTypeRef) -> UInt64
    typealias WindowIteratorGetAttributesFunc = @convention(c) (CFTypeRef) -> UInt32
    typealias WindowIteratorGetParentIDFunc = @convention(c) (CFTypeRef) -> UInt32

    var getOnScreenWindowList: GetOnScreenWindowListFunc?
    var windowQueryWindows: WindowQueryWindowsFunc
    var windowQueryResultCopyWindows: WindowQueryResultCopyWindowsFunc
    var windowIteratorGetCount: WindowIteratorGetCountFunc
    var windowIteratorAdvance: WindowIteratorAdvanceFunc
    var windowIteratorGetCornerRadii: WindowIteratorGetCornerRadiiFunc
    var windowIteratorGetResolvedCornerRadii: WindowIteratorGetCornerRadiiFunc?
    var windowIteratorGetBounds: WindowIteratorGetBoundsFunc
    var windowIteratorGetWindowID: WindowIteratorGetWindowIDFunc
    var windowIteratorGetPID: WindowIteratorGetPIDFunc
    var windowIteratorGetLevel: WindowIteratorGetLevelFunc
    var windowIteratorGetTags: WindowIteratorGetTagsFunc
    var windowIteratorGetAttributes: WindowIteratorGetAttributesFunc
    var windowIteratorGetParentID: WindowIteratorGetParentIDFunc

    init(resolver: inout SkyLightSymbolResolver) {
        getOnScreenWindowList = resolver.resolveOptional(
            "SLSGetOnScreenWindowList", as: GetOnScreenWindowListFunc.self
        )
        windowQueryWindows = resolver.resolve("SLSWindowQueryWindows", as: WindowQueryWindowsFunc.self)
        windowQueryResultCopyWindows = resolver.resolve(
            "SLSWindowQueryResultCopyWindows",
            as: WindowQueryResultCopyWindowsFunc.self
        )
        windowIteratorGetCount = resolver.resolve("SLSWindowIteratorGetCount", as: WindowIteratorGetCountFunc.self)
        windowIteratorAdvance = resolver.resolve("SLSWindowIteratorAdvance", as: WindowIteratorAdvanceFunc.self)
        windowIteratorGetCornerRadii = resolver.resolve(
            "SLSWindowIteratorGetCornerRadii",
            as: WindowIteratorGetCornerRadiiFunc.self
        )
        windowIteratorGetResolvedCornerRadii = resolver.resolveOptional(
            "SLSWindowIteratorGetResolvedCornerRadii",
            as: WindowIteratorGetCornerRadiiFunc.self
        )
        windowIteratorGetBounds = resolver.resolve("SLSWindowIteratorGetBounds", as: WindowIteratorGetBoundsFunc.self)
        windowIteratorGetWindowID = resolver.resolve(
            "SLSWindowIteratorGetWindowID",
            as: WindowIteratorGetWindowIDFunc.self
        )
        windowIteratorGetPID = resolver.resolve("SLSWindowIteratorGetPID", as: WindowIteratorGetPIDFunc.self)
        windowIteratorGetLevel = resolver.resolve("SLSWindowIteratorGetLevel", as: WindowIteratorGetLevelFunc.self)
        windowIteratorGetTags = resolver.resolve("SLSWindowIteratorGetTags", as: WindowIteratorGetTagsFunc.self)
        windowIteratorGetAttributes = resolver.resolve(
            "SLSWindowIteratorGetAttributes",
            as: WindowIteratorGetAttributesFunc.self
        )
        windowIteratorGetParentID = resolver.resolve(
            "SLSWindowIteratorGetParentID",
            as: WindowIteratorGetParentIDFunc.self
        )
    }
}
