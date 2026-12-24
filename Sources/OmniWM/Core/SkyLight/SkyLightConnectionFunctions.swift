// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct SkyLightConnectionFunctions {
    typealias MainConnectionIDFunc = @convention(c) () -> Int32
    typealias NewConnectionFunc = @convention(c) (Int32, UnsafeMutablePointer<Int32>) -> CGError
    typealias ReleaseConnectionFunc = @convention(c) (Int32) -> CGError

    var mainConnectionID: MainConnectionIDFunc
    var newConnection: NewConnectionFunc?
    var releaseConnection: ReleaseConnectionFunc?

    init(resolver: inout SkyLightSymbolResolver) {
        mainConnectionID = resolver.resolve("SLSMainConnectionID", as: MainConnectionIDFunc.self)
        newConnection = resolver.resolveOptional("SLSNewConnection", as: NewConnectionFunc.self)
        releaseConnection = resolver.resolveOptional("SLSReleaseConnection", as: ReleaseConnectionFunc.self)
    }
}
