// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics

// Thaw 2.1.0 posts no state event, so the hidden-section state is read from its window list.
struct ShellThaw: Equatable, Sendable, ShellValueWritable {
    var running = false
    var hiddenExpanded = false
    var thawBarOpen = false

    func write(into writer: inout ShellValueWriter) {
        writer.map(3)
        writer.key("running")
        writer.bool(running)
        writer.key("hiddenExpanded")
        writer.bool(hiddenExpanded)
        writer.key("thawBarOpen")
        writer.bool(thawBarOpen)
    }
}

struct ThawWindow: Equatable, Sendable {
    var title: String?
    var width: Double
    var onScreen: Bool
}

extension ShellThaw {
    static let bundleIdentifier = "com.stonerl.Thaw"
    static let hiddenItemTitle = "Thaw.ControlItem.Hidden"
    static let barTitle = "Thaw Bar"
    // Thaw 2.1.0 collapses the hidden control item to about 10000 pt. Newer builds collapse it to
    // 0 or 1 pt. An expanded item is a few dozen pt wide, so both ends read as collapsed.
    static let collapsedWideWidth = 1000.0
    static let collapsedNarrowWidth = 2.0

    static func resolve(running: Bool, windows: [ThawWindow]) -> ShellThaw {
        guard running else { return ShellThaw() }
        // Window titles need Screen Recording access. Without them the hidden item is not found and
        // hiddenExpanded stays false, because Thaw also owns other wide windows.
        let hiddenExpanded = windows.first(where: { $0.title == hiddenItemTitle }).map {
            $0.width > collapsedNarrowWidth && $0.width < collapsedWideWidth
        } ?? false
        let barOpen = windows.contains { $0.title == barTitle && $0.onScreen }
        return ShellThaw(running: true, hiddenExpanded: hiddenExpanded, thawBarOpen: barOpen)
    }
}

@MainActor
final class ThawMonitor: ShellDeviceSource {
    struct Source: Sendable {
        var processIdentifiers: @Sendable () -> [pid_t]
        var windows: @Sendable ([pid_t]) -> [ThawWindow]
        var canReadWindowTitles: @Sendable () -> Bool = { true }
        var performsWindowQueryAsynchronously: Bool = false

        static let live = Source(
            processIdentifiers: {
                NSRunningApplication.runningApplications(withBundleIdentifier: ShellThaw.bundleIdentifier)
                    .filter { !$0.isTerminated }
                    .map(\.processIdentifier)
            },
            windows: { ThawMonitor.liveWindows(of: Set($0)) },
            canReadWindowTitles: { PrivacyAccess.allowsScreenCapture },
            performsWindowQueryAsynchronously: true
        )
    }

    static let interval = DispatchTimeInterval.seconds(1)
    private nonisolated static let queue = DispatchQueue(label: "com.barut.OmniWM.shell.thaw", qos: .utility)

    private(set) var value: ShellThaw?
    var onChange: ((ShellThaw?) -> Void)?
    private let source: Source
    private let center: NotificationCenter
    private var observers: [any NSObjectProtocol] = []
    private var timer: DispatchSourceTimer?
    private var refreshGeneration: UInt64 = 0
    private var pollingGeneration: UInt64 = 0

    init(source: Source = .live, notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.source = source
        center = notificationCenter
    }

    isolated deinit {
        for observer in observers { center.removeObserver(observer) }
        timer?.cancel()
    }

    var isPolling: Bool {
        timer != nil
    }

    var isObserving: Bool {
        !observers.isEmpty
    }

    func setListening(_ listening: Bool) {
        guard listening != isObserving else { return }
        guard listening else {
            refreshGeneration &+= 1
            for observer in observers { center.removeObserver(observer) }
            observers = []
            stopPolling()
            value = nil
            return
        }
        // Thaw starting or quitting is the only trigger that starts or stops the timer, so an
        // absent Thaw costs one process lookup per launch or quit and no polling.
        observers = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification]
            .map { name in
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    guard app?.bundleIdentifier == ShellThaw.bundleIdentifier else { return }
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
        refresh()
    }

    func refresh() {
        guard isObserving else { return }
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let processes = source.processIdentifiers()
        guard !processes.isEmpty else {
            received(ShellThaw())
            stopPolling()
            return
        }
        if source.performsWindowQueryAsynchronously {
            let source = source
            Self.queue.async { [weak self] in
                let windows = source.canReadWindowTitles() ? source.windows(processes) : []
                let reading = ShellThaw.resolve(running: true, windows: windows)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.isObserving, self.refreshGeneration == generation else { return }
                        self.received(reading)
                        if reading.running { self.startPolling() } else { self.stopPolling() }
                    }
                }
            }
            return
        }
        let windows = source.canReadWindowTitles() ? source.windows(processes) : []
        let reading = ShellThaw.resolve(running: true, windows: windows)
        received(reading)
        startPolling()
    }

    private func received(_ reading: ShellThaw) {
        guard isObserving, reading != value else { return }
        let previous = value
        value = reading
        if previous?.running != reading.running {
            Log.thaw.notice("Thaw state changed: running=\(reading.running)")
        } else {
            Log.thaw.debug(
                "Thaw state changed: hiddenExpanded=\(reading.hiddenExpanded) thawBarOpen=\(reading.thawBarOpen)"
            )
        }
        onChange?(reading)
    }

    private func startPolling() {
        guard timer == nil else { return }
        pollingGeneration &+= 1
        let generation = pollingGeneration
        let timer = DispatchSource.makeTimerSource(queue: Self.queue)
        timer.schedule(deadline: .now() + Self.interval, repeating: Self.interval, leeway: .milliseconds(250))
        let source = source
        timer.setEventHandler { @Sendable [weak self] in
            let processes = source.processIdentifiers()
            let windows = !processes.isEmpty && source.canReadWindowTitles() ? source.windows(processes) : []
            let reading = ShellThaw.resolve(running: !processes.isEmpty, windows: windows)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isPolling, self.pollingGeneration == generation else { return }
                    self.received(reading)
                    if !reading.running { self.stopPolling() }
                }
            }
        }
        timer.resume()
        self.timer = timer
    }

    private func stopPolling() {
        pollingGeneration &+= 1
        timer?.cancel()
        timer = nil
    }

    private nonisolated static func liveWindows(of processes: Set<pid_t>) -> [ThawWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            Log.thaw.error("CGWindowListCopyWindowInfo returned nil while inspecting Thaw windows")
            return []
        }
        return list.compactMap { entry in
            guard let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  processes.contains(pid) else { return nil }
            let bounds = (entry[kCGWindowBounds as String] as? NSDictionary)
                .flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
            return ThawWindow(
                title: entry[kCGWindowName as String] as? String,
                width: Double(bounds?.width ?? 0),
                onScreen: (entry[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            )
        }
    }
}
