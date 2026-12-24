// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

enum FrontmostMenuTitles {
    // Distance from the left edge of the display that holds the right-most title to that title's right edge.
    // Frames and displays share one coordinate space. Nil when no title frame lies on a display.
    static func extent(titleFrames: [CGRect], displays: [CGRect]) -> CGFloat? {
        guard let last = titleFrames.filter({ !$0.isEmpty }).max(by: { $0.maxX < $1.maxX }),
              let display = displays.first(where: {
                  $0.minX ... $0.maxX ~= last.midX && $0.minY ... $0.maxY ~= last.midY
              })
        else { return nil }
        return max(0, last.maxX - display.minX)
    }

    nonisolated static func readTitleFrames(pid: pid_t) -> [CGRect]? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, MenuBarItemLocator.messagingTimeoutSeconds)
        var bar: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &bar) == .success,
              let bar, CFGetTypeID(bar) == AXUIElementGetTypeID()
        else { return nil }
        var children: CFTypeRef?
        let menuBar = unsafeDowncast(bar, to: AXUIElement.self)
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &children) == .success,
              let items = children as? [AXUIElement]
        else { return nil }
        let frames = items.compactMap { MenuBarItemLocator.frame(of: $0) }
        return frames.isEmpty ? nil : frames
    }
}

@MainActor
final class FrontmostMenuTitleWatcher {
    typealias Read = @Sendable (pid_t) -> [CGRect]?

    private static let queue = DispatchQueue(label: "com.barut.OmniWM.frontmostMenuTitles", qos: .userInitiated)

    private(set) var extent: CGFloat?
    var onChange: (() -> Void)?
    private let read: Read
    private let displays: @MainActor () -> [CGRect]
    private var token: NSObjectProtocol?
    private var generation = 0

    init(
        read: @escaping Read = { FrontmostMenuTitles.readTitleFrames(pid: $0) },
        displays: @escaping @MainActor () -> [CGRect] = {
            Monitor.current().map { ScreenCoordinateSpace.toWindowServer(rect: $0.frame) }
        }
    ) {
        self.read = read
        self.displays = displays
    }

    isolated deinit {
        if let token { NSWorkspace.shared.notificationCenter.removeObserver(token) }
    }

    var isActive: Bool {
        token != nil
    }

    func setActive(_ active: Bool) {
        guard active else { return stop() }
        guard token == nil else { return }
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

    func activated(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        refresh(pid: app.processIdentifier)
    }

    func refresh(pid: pid_t) {
        generation &+= 1
        let current = generation
        let read = read
        Self.queue.async { [weak self] in
            let frames = read(pid)
            Task { @MainActor [weak self] in
                guard let self, generation == current else { return }
                publish(frames.flatMap { FrontmostMenuTitles.extent(titleFrames: $0, displays: displays()) })
            }
        }
    }

    private func stop() {
        if let token { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        token = nil
        generation &+= 1
        publish(nil)
    }

    private func publish(_ next: CGFloat?) {
        guard extent != next else { return }
        extent = next
        onChange?()
    }
}
