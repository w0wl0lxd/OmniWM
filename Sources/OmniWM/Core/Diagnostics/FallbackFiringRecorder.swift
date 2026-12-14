// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import os

enum FallbackCategory: String, CaseIterable, Sendable {
    case skylight
    case ax
    case input
    case capture
    case monitor
    case system
}

final class FallbackFiringRecorder: @unchecked Sendable {
    static let shared = FallbackFiringRecorder()
    static let defaultMaxDistinctKeys = 256
    private static let overflowKey = "_overflow"

    private let maxDistinctKeys: Int
    private let counts = OSAllocatedUnfairLock(initialState: [String: Int]())

    init(maxDistinctKeys: Int = FallbackFiringRecorder.defaultMaxDistinctKeys) {
        self.maxDistinctKeys = max(1, maxDistinctKeys)
    }

    func note(_ category: FallbackCategory, _ key: String, _ amount: Int = 1) {
        guard amount > 0 else { return }
        let fullKey = "\(category.rawValue)/\(RuntimeTraceLimits.boundedString(key, maxBytes: 128))"
        counts.withLock { counts in
            if counts[fullKey] != nil || counts.count < maxDistinctKeys {
                counts[fullKey, default: 0] &+= amount
            } else {
                counts["\(category.rawValue)/\(Self.overflowKey)", default: 0] &+= amount
            }
        }
    }

    func count(_ category: FallbackCategory, _ key: String) -> Int {
        let fullKey = "\(category.rawValue)/\(RuntimeTraceLimits.boundedString(key, maxBytes: 128))"
        return counts.withLock { $0[fullKey] ?? 0 }
    }

    func dump() -> String {
        let snapshot = counts.withLock { $0 }
        guard !snapshot.isEmpty else { return "none — no fallback/failure has fired since launch" }
        var lines: [String] = []
        for category in FallbackCategory.allCases {
            let entries = snapshot
                .filter { $0.key.hasPrefix("\(category.rawValue)/") }
                .sorted { $0.key < $1.key }
            guard !entries.isEmpty else { continue }
            lines.append("[\(category.rawValue)]")
            for (key, value) in entries {
                lines.append("  \(key.dropFirst(category.rawValue.count + 1))=\(value)")
            }
        }
        return lines.joined(separator: "\n")
    }

    func reset() {
        counts.withLock { $0.removeAll() }
    }
}
