// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

@MainActor
final class AppInfoCache {
    struct AppInfo {
        let name: String?
        let bundleId: String?
        let icon: NSImage?
        let activationPolicy: NSApplication.ActivationPolicy
    }

    struct WindowPresentation {
        let name: String?
        let title: String?
        let icon: NSImage?
    }

    private var cache: [pid_t: AppInfo] = [:]
    private var insertionOrder: [pid_t] = []
    private let maxEntries = 128
    private var missingPIDs: [pid_t: ContinuousClock.Instant] = [:]
    private let maxMissingEntries = 256
    private let missingTTL: Duration = .seconds(5)
    private let now: () -> ContinuousClock.Instant
    private let windowIcons = NSCache<NSString, NSImage>()

    init(now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.now = now
        windowIcons.countLimit = maxEntries
    }

    func presentation(
        for entry: WindowState,
        title: @autoclosure () -> String? = nil,
        cachedProcessOnly: Bool = false
    ) -> WindowPresentation {
        if let hosted = entry.target.hostedMetadata {
            let key = hosted.icon as NSString
            let icon: NSImage?
            if let cached = windowIcons.object(forKey: key) {
                icon = cached
            } else {
                icon = NSImage(systemSymbolName: hosted.icon, accessibilityDescription: nil)
                if let icon { windowIcons.setObject(icon, forKey: key) }
            }
            return WindowPresentation(name: hosted.title, title: hosted.title, icon: icon)
        }
        let app = cachedProcessOnly ? cache[entry.pid] : info(for: entry.pid)
        return WindowPresentation(name: app?.name, title: title(), icon: app?.icon)
    }

    func evict(pid: pid_t) {
        missingPIDs.removeValue(forKey: pid)
        guard cache.removeValue(forKey: pid) != nil else { return }
        insertionOrder.removeAll { $0 == pid }
    }

    func info(
        for pid: pid_t,
        load: @MainActor (pid_t) -> AppInfo?
    ) -> AppInfo? {
        if let cached = cache[pid] { return cached }
        guard let info = load(pid) else { return nil }
        return store(info, for: pid)
    }

    func info(for pid: pid_t) -> AppInfo? {
        infoCachingMisses(for: pid) { pid in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
            return AppInfo(
                name: app.localizedName,
                bundleId: app.bundleIdentifier,
                icon: app.icon,
                activationPolicy: app.activationPolicy
            )
        }
    }

    func infoCachingMisses(
        for pid: pid_t,
        load: @MainActor (pid_t) -> AppInfo?
    ) -> AppInfo? {
        if let cached = cache[pid] { return cached }
        let timestamp = now()
        if let missingAt = missingPIDs[pid], timestamp - missingAt < missingTTL {
            return nil
        }
        guard let info = load(pid) else {
            if missingPIDs.count >= maxMissingEntries {
                missingPIDs = missingPIDs.filter { timestamp - $0.value < missingTTL }
                if missingPIDs.count >= maxMissingEntries {
                    missingPIDs.removeAll(keepingCapacity: true)
                }
            }
            missingPIDs[pid] = timestamp
            return nil
        }
        return store(info, for: pid)
    }

    private func store(_ info: AppInfo, for pid: pid_t) -> AppInfo {
        missingPIDs.removeValue(forKey: pid)
        if cache[pid] != nil {
            insertionOrder.removeAll { $0 == pid }
        } else if cache.count >= maxEntries, let oldest = insertionOrder.first {
            insertionOrder.removeFirst()
            cache.removeValue(forKey: oldest)
        }
        cache[pid] = info
        insertionOrder.append(pid)
        return info
    }

    func name(for pid: pid_t) -> String? {
        info(for: pid)?.name
    }

    func bundleId(for pid: pid_t) -> String? {
        info(for: pid)?.bundleId
    }

    func cachedBundleId(for pid: pid_t) -> String? {
        cache[pid]?.bundleId
    }

    func withCachedBundleId<R>(for pid: pid_t, _ read: (borrowing String?) -> R) -> R {
        guard let index = cache.index(forKey: pid) else { return read(nil) }
        func project(_ info: inout AppInfo) -> R {
            read(info.bundleId)
        }
        return project(&cache.values[index])
    }

    func withCachedName<R>(for pid: pid_t, _ read: (borrowing String?) -> R) -> R {
        guard let index = cache.index(forKey: pid) else { return read(nil) }
        func project(_ info: inout AppInfo) -> R {
            read(info.name)
        }
        return project(&cache.values[index])
    }

    func withCachedIdentity(for pid: pid_t, _ read: (borrowing String?, borrowing String?) -> Void) {
        guard let index = cache.index(forKey: pid) else { return read(nil, nil) }
        func project(_ info: inout AppInfo) {
            read(info.bundleId, info.name)
        }
        project(&cache.values[index])
    }

    func hasCachedInfo(for pid: pid_t) -> Bool {
        cache.index(forKey: pid) != nil
    }
}
