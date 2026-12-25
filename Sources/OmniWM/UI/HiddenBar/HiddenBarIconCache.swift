// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

@MainActor
final class HiddenBarIconCache {
    private(set) var icons: [MenuBarItemKey: CapturedIcon] = [:]
    private var resolvedItemsByBundleID: [String: [ResolvedMenuBarItem]] = [:]
    private var authoritativelyCapturedKeys: Set<MenuBarItemKey> = []
    var onChange: (() -> Void)?

    func replaceResolvedItems(
        _ itemsByBundleID: [String: [ResolvedMenuBarItem]],
        capturedIcons: [MenuBarItemKey: CapturedIcon] = [:],
        replacingCapturedIcons: Bool = false
    ) {
        var changed = false
        for (bundleID, items) in itemsByBundleID {
            let sortedItems = items.sorted { $0.key.ordinal < $1.key.ordinal }
            let keys = sortedItems.map(\.key)
            let previousKeys = resolvedItemsByBundleID[bundleID]?.map(\.key)
            resolvedItemsByBundleID[bundleID] = sortedItems
            if previousKeys != keys {
                changed = true
            }
            let resolvedKeys = Set(keys)
            authoritativelyCapturedKeys = authoritativelyCapturedKeys.filter {
                $0.bundleID != bundleID || resolvedKeys.contains($0)
            }
            if replacingCapturedIcons {
                authoritativelyCapturedKeys.formUnion(resolvedKeys)
            }
            let stale = icons.keys.filter { key in
                guard key.bundleID == bundleID else { return false }
                if !resolvedKeys.contains(key) {
                    return true
                }
                return replacingCapturedIcons && capturedIcons[key] == nil
            }
            for key in stale {
                icons.removeValue(forKey: key)
                changed = true
            }
        }
        let resolvedKeys = Set(resolvedItemsByBundleID.values.flatMap { $0.map(\.key) })
        for (key, icon) in capturedIcons
            where resolvedKeys.contains(key) && !Self.isVisuallyEqual(icons[key], icon)
        {
            icons[key] = icon
            changed = true
        }
        if changed {
            onChange?()
        }
    }

    func resolvedItems(for bundleID: String) -> [(key: MenuBarItemKey, icon: CapturedIcon?)]? {
        guard let items = resolvedItemsByBundleID[bundleID] else { return nil }
        return items.map { ($0.key, icons[$0.key]) }
    }

    func resolvedSnapshot(for bundleID: String) -> [ResolvedMenuBarItem]? {
        resolvedItemsByBundleID[bundleID]
    }

    func hasResolvedItems(for bundleID: String) -> Bool {
        resolvedItemsByBundleID[bundleID] != nil
    }

    func needsIconCapture(for bundleID: String, screenCaptureAllowed: Bool) -> Bool {
        guard let items = resolvedItemsByBundleID[bundleID] else { return true }
        guard screenCaptureAllowed else { return false }
        return items.contains { icons[$0.key] == nil && !authoritativelyCapturedKeys.contains($0.key) }
    }

    func prune(keeping bundleIDs: Set<String>) {
        let staleIcons = icons.keys.filter { !bundleIDs.contains($0.bundleID) }
        let staleBundles = resolvedItemsByBundleID.keys.filter { !bundleIDs.contains($0) }
        authoritativelyCapturedKeys = authoritativelyCapturedKeys.filter { bundleIDs.contains($0.bundleID) }
        guard !staleIcons.isEmpty || !staleBundles.isEmpty else { return }
        for key in staleIcons {
            icons.removeValue(forKey: key)
        }
        for bundleID in staleBundles {
            resolvedItemsByBundleID.removeValue(forKey: bundleID)
        }
        onChange?()
    }

    nonisolated static func isVisuallyEqual(_ lhs: CapturedIcon?, _ rhs: CapturedIcon?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        if lhs.image === rhs.image, lhs.scale == rhs.scale { return true }
        guard lhs.scale == rhs.scale,
              lhs.image.width == rhs.image.width,
              lhs.image.height == rhs.image.height,
              let dataA = lhs.image.dataProvider?.data,
              let dataB = rhs.image.dataProvider?.data
        else { return false }
        return CFEqual(dataA, dataB)
    }
}
