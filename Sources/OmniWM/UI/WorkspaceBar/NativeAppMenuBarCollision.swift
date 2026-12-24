// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

struct NativeMenuBarItemMetric: Equatable, Sendable {
    let x: CGFloat
    let width: CGFloat
    let title: String
}

enum NativeAppMenuBarCollision {
    static let defaultMargin = WorkspaceBarGeometry.notchGap
    static let defaultHysteresis: CGFloat = 16
    static let appleMenuLeadingWidth: CGFloat = 38
    static let itemHorizontalPadding: CGFloat = 18
    static let leadingScreenInset: CGFloat = 8
    static let contiguousClusterMaxGap: CGFloat = 80
    private static let roundingTolerance: CGFloat = 0.5

    // Distance from the left edge of a display to the right edge of the app menus drawn on it.
    // macOS moves a title that does not fit left of the notch to its right side, so the gap there can be wide.
    // Pass the notch's distance from the same edge to count those titles too.
    static func menuSpan(
        items: [NativeMenuBarItemMetric],
        notchOffset: CGFloat? = nil,
        titleWidth: (String, Bool) -> CGFloat = defaultTitleWidth
    ) -> CGFloat? {
        guard !items.isEmpty else { return nil }

        let measured = items.filter { $0.width > 0 }.sorted { $0.x < $1.x }
        if let first = measured.first {
            let fullSpan = leadingScreenInset + (measured.map { $0.x + $0.width }.max() ?? first.x) - first.x
            if let notchOffset, fullSpan > notchOffset { return fullSpan }

            var clusterMaxX = first.x + first.width
            for item in measured.dropFirst() {
                if item.x - clusterMaxX > contiguousClusterMaxGap {
                    break
                }
                clusterMaxX = max(clusterMaxX, item.x + item.width)
            }
            return leadingScreenInset + (clusterMaxX - first.x)
        }

        // macOS zeroes the menu item frames while the menu bar is hidden, so only the titles are left to measure.
        let titledItems = items.filter { !$0.title.isEmpty }
        guard !titledItems.isEmpty else { return nil }

        var span = appleMenuLeadingWidth
        for (index, item) in titledItems.enumerated() {
            if index == 0, item.title == "Apple" || item.title == "\u{F8FF}" {
                continue
            }
            let isAppMenu = index == 1 || (index == 0 && item.title != "Apple")
            span += titleWidth(item.title, isAppMenu) + itemHorizontalPadding
        }
        return span
    }

    // Measured frames beat the title estimate for the same menus. Hiding the menu bar must not change the verdict.
    static func retainingMeasuredFrames(
        _ next: [NativeMenuBarItemMetric],
        over previous: [NativeMenuBarItemMetric]
    ) -> [NativeMenuBarItemMetric] {
        guard !next.contains(where: { $0.width > 0 }),
              previous.contains(where: { $0.width > 0 }),
              next.map(\.title) == previous.map(\.title)
        else { return next }
        return previous
    }

    static func leftmostIslandMinX(
        panelFrames: [CGRect],
        monitorMinX: CGFloat,
        maxBoundaryX: CGFloat
    ) -> CGFloat? {
        panelFrames
            .filter { $0.width > 0 && $0.minX >= monitorMinX && $0.minX < maxBoundaryX }
            .map(\.minX)
            .min()
    }

    // The bar shrinks its islands to clear the menus, so the island edge depends on the extent it is laid out for.
    static func collides(
        menuSpan: CGFloat?,
        monitorMinX: CGFloat,
        margin: CGFloat = defaultMargin,
        currentlyCompact: Bool = false,
        hysteresis: CGFloat = defaultHysteresis,
        leftIslandMinX: (CGFloat) -> CGFloat?
    ) -> Bool {
        guard let menuSpan else { return false }
        let extent = menuSpan + (currentlyCompact ? hysteresis : 0)
        guard let islandMinX = leftIslandMinX(extent) else { return false }
        return monitorMinX + extent + margin > islandMinX + roundingTolerance
    }

    static func defaultTitleWidth(_ title: String, isBold: Bool) -> CGFloat {
        let baseFont = NSFont.menuBarFont(ofSize: 0)
        let font = isBold
            ? NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
            : baseFont
        let size = (title as NSString).size(withAttributes: [.font: font])
        return ceil(size.width)
    }

    nonisolated static func readItems(pid: pid_t) -> [NativeMenuBarItemMetric] {
        guard AXIsProcessTrusted() else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, MenuBarItemLocator.messagingTimeoutSeconds)
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &barRef) == .success,
              let menuBar = AXUIElement.from(barRef)
        else { return [] }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement]
        else { return [] }
        return children.map { child in
            let frame = MenuBarItemLocator.frame(of: child) ?? .zero
            var titleRef: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(child, kAXTitleAttribute as CFString, &titleRef)
            return NativeMenuBarItemMetric(x: frame.minX, width: frame.width, title: titleRef as? String ?? "")
        }
    }
}

@MainActor
final class NativeAppMenuBarWatcher {
    typealias Read = @Sendable (pid_t) -> [NativeMenuBarItemMetric]

    static let cacheTTL: Duration = .seconds(2)
    static let recheckDelay: Duration = .milliseconds(250)
    private static let queue = DispatchQueue(label: "com.barut.OmniWM.nativeAppMenuBar", qos: .userInitiated)

    private(set) var items: [NativeMenuBarItemMetric] = []
    var onChange: (() -> Void)?
    private let read: Read
    private let clock = ContinuousClock()
    private var token: NSObjectProtocol?
    private var recheckTask: Task<Void, Never>?
    private var lastTarget: NSRunningApplication?
    private var itemsPid: pid_t?
    private var lastRefresh: ContinuousClock.Instant?
    private var generation = 0

    init(read: @escaping Read = { NativeAppMenuBarCollision.readItems(pid: $0) }) {
        self.read = read
    }

    isolated deinit {
        recheckTask?.cancel()
        if let token { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }

    var isActive: Bool {
        token != nil
    }

    var targetApplication: NSRunningApplication? {
        guard let lastTarget, !lastTarget.isTerminated else { return nil }
        return lastTarget
    }

    func setActive(_ active: Bool) {
        guard active else { return stop() }
        guard token == nil else { return refreshIfStale() }
        token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.activated(app) }
        }
        activated(NSWorkspace.shared.frontmostApplication)
    }

    func refresh(pid: pid_t) {
        generation &+= 1
        let current = generation
        let read = read
        lastRefresh = clock.now
        Self.queue.async { [weak self] in
            let next = read(pid)
            Task { @MainActor [weak self] in
                guard let self, generation == current else { return }
                publish(next, pid: pid)
            }
        }
    }

    private func activated(_ app: NSRunningApplication?) {
        if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            lastTarget = app
        }
        guard let pid = targetApplication?.processIdentifier else { return }
        refresh(pid: pid)
        recheckTask?.cancel()
        recheckTask = Task { [weak self] in
            try? await Task.sleep(for: Self.recheckDelay)
            guard !Task.isCancelled, let self, isActive else { return }
            refresh(pid: pid)
        }
    }

    private func refreshIfStale() {
        guard let pid = targetApplication?.processIdentifier else { return }
        if let lastRefresh, lastRefresh.duration(to: clock.now) < Self.cacheTTL { return }
        refresh(pid: pid)
    }

    private func stop() {
        guard let token else { return }
        NSWorkspace.shared.notificationCenter.removeObserver(token)
        self.token = nil
        recheckTask?.cancel()
        recheckTask = nil
        generation &+= 1
        lastRefresh = nil
        itemsPid = nil
        items = []
    }

    private func publish(_ next: [NativeMenuBarItemMetric], pid: pid_t) {
        let previous = itemsPid == pid ? items : []
        let resolved = next.isEmpty
            ? previous
            : NativeAppMenuBarCollision.retainingMeasuredFrames(next, over: previous)
        itemsPid = pid
        guard items != resolved else { return }
        items = resolved
        onChange?()
    }
}
