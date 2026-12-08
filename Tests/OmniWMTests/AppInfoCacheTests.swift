// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class AppInfoCacheTests: XCTestCase {
    func testNegativeLookupCachesMissingPIDUntilTTLExpiresOrEvicted() {
        var now = ContinuousClock.now
        let cache = AppInfoCache(now: { now })
        let pid: pid_t = 999_991
        var loads = 0

        XCTAssertNil(cache.infoCachingMisses(for: pid) { _ in
            loads += 1
            return nil
        })
        XCTAssertNil(cache.infoCachingMisses(for: pid) { _ in
            loads += 1
            return nil
        })
        XCTAssertEqual(loads, 1)

        cache.evict(pid: pid)
        XCTAssertNil(cache.infoCachingMisses(for: pid) { _ in
            loads += 1
            return nil
        })
        XCTAssertEqual(loads, 2)

        now = now.advanced(by: .seconds(6))
        let resolved = AppInfoCache.AppInfo(
            name: "Reused",
            bundleId: "org.example.reused",
            icon: nil,
            activationPolicy: .regular
        )
        let loaded = cache.infoCachingMisses(for: pid) { _ in
            loads += 1
            return resolved
        }
        XCTAssertEqual(loads, 3)
        XCTAssertEqual(loaded?.bundleId, "org.example.reused")
        XCTAssertEqual(cache.cachedBundleId(for: pid), "org.example.reused")
    }
}
