// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import QuartzCore

private final class DisplayLinkWeakTarget: NSObject {
    weak var controller: LayoutRefreshController?
    let displayId: CGDirectDisplayID?

    init(_ controller: LayoutRefreshController, displayId: CGDirectDisplayID? = nil) {
        self.controller = controller
        self.displayId = displayId
    }

    @MainActor @objc func displayLinkFired(_ displayLink: CADisplayLink) {
        guard let controller else {
            displayLink.invalidate()
            return
        }
        controller.handleDisplayLinkFired(displayLink, hintedDisplayId: displayId)
    }
}

private final class ScreenChangeWeakObserver: NSObject {
    weak var controller: LayoutRefreshController?

    init(_ controller: LayoutRefreshController, name: Notification.Name) {
        self.controller = controller
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange),
            name: name,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func screenParametersDidChange() {
        guard let controller else { return }
        Task { @MainActor [weak controller] in
            controller?.handleScreenParametersChanged()
        }
    }
}

extension LayoutRefreshController {
    enum DisplayLinkStopReason {
        case idle
        case noWork
        case monitorDisconnect
        case reset
    }

    func setup() {
        detectRefreshRates()
        if layoutState.screenChangeObserver == nil {
            layoutState.screenChangeObserver = ScreenChangeWeakObserver(
                self,
                name: NSApplication.didChangeScreenParametersNotification
            )
        }
        startWallpaperStoreObservation()
    }

    func startWallpaperStoreObservation(
        store: URL = ShellWallpaperPaletteWriter.store,
        makeObservation: (@escaping @MainActor () -> Void) -> ShellDirectoryObservation = {
            ShellDirectoryObservation(onChange: $0)
        }
    ) {
        guard layoutState.wallpaperStoreObservation == nil else { return }
        let observation = makeObservation { [weak self] in
            self?.syncWallpaperStoreObservation(store: store)
            self?.workspaceSwipe.invalidateBackdrops()
        }
        layoutState.wallpaperStoreObservation = observation
        syncWallpaperStoreObservation(store: store)
    }

    private func syncWallpaperStoreObservation(store: URL) {
        layoutState.wallpaperStoreObservation?.sync(
            paths: [store, store.appendingPathComponent("Index.plist")],
            recursivePaths: [store]
        )
    }

    func getOrCreateDisplayLink(for displayId: CGDirectDisplayID) -> CADisplayLink? {
        if let existing = layoutState.displayLinksByDisplay[displayId] {
            return existing
        }
        if displayLinkCreationAllowedForTests?(displayId) == false {
            return nil
        }

        guard let screen = NSScreen.screens.first(where: { $0.displayId == displayId }) else {
            return nil
        }
        let target = DisplayLinkWeakTarget(self, displayId: displayId)
        let link = screen.displayLink(target: target, selector: #selector(DisplayLinkWeakTarget.displayLinkFired(_:)))
        let maxFPS = screen.maximumFramesPerSecond
        if maxFPS > 60 {
            let maximumRate = Float(maxFPS)
            let minimumRate = Float(min(80, maxFPS))
            link.preferredFrameRateRange = CAFrameRateRange(
                minimum: minimumRate,
                maximum: maximumRate,
                preferred: maximumRate
            )
        }
        layoutState.displayLinksByDisplay[displayId] = link
        if var counters = performanceCounters {
            counters.displayLinksCreated &+= 1
            counters.activeDisplayLinks = layoutState.displayLinksByDisplay.count
            counters.activeDisplayLinkHighWater = max(
                counters.activeDisplayLinkHighWater,
                counters.activeDisplayLinks
            )
            performanceCounters = counters
        }
        return link
    }

    fileprivate func handleScreenParametersChanged() {
        if case .workspaceSwitch = controller?.mouseEventHandler.state.activeGestureMode {
            controller?.mouseEventHandler.abortActiveGestureIfNeeded()
        }
        workspaceSwipe.cancelAll(reason: "display-change")
        workspaceSwipe.invalidateBackdrops()
        let activeDisplayIds = Set(NSScreen.screens.compactMap(\.displayId))
        for displayId in Array(layoutState.displayLinksByDisplay.keys) where !activeDisplayIds.contains(displayId) {
            cleanupForMonitorDisconnect(displayId: displayId, migrateAnimations: false)
        }
        detectRefreshRates()
        controller?.syncMonitorsToNiriEngine()
        controller?.surfaceReconciler.noteWorldChanged()
        screenParametersHandledForTests?()
    }

    func cleanupForMonitorDisconnect(displayId: CGDirectDisplayID, migrateAnimations: Bool) {
        if controller?.mouseEventHandler.state.modifierMouseResize?.monitorId.displayId == displayId {
            controller?.mouseEventHandler.cancelModifierMouseResize(settles: false)
        }
        workspaceSwipe.cancelFlights(onDisplay: displayId, reason: "display-disconnected")
        if let workspaceId = niriHandler.scrollAnimationByDisplay[displayId] {
            niriHandler.terminateViewportGesture(
                for: workspaceId,
                disposition: .settleLiveOffset
            )
        }
        if controller?.mouseEventHandler.state.lockedGestureContext?.monitorId.displayId == displayId {
            controller?.mouseEventHandler.abortActiveGestureIfNeeded()
        }
        invalidateDisplayLink(for: displayId, reason: .monitorDisconnect)

        if migrateAnimations {
            if let workspaceId = niriHandler.scrollAnimationByDisplay.removeValue(forKey: displayId) {
                startScrollAnimation(for: workspaceId)
            }
        } else if let workspaceId = niriHandler.scrollAnimationByDisplay.removeValue(forKey: displayId) {
            niriHandler.cancelAnimationMotion(for: workspaceId)
        }
        stopDwindleAnimation(for: displayId)
    }

    private func detectRefreshRates() {
        layoutState.refreshRateByDisplay.removeAll()
        var backingScales: [CGDirectDisplayID: CGFloat] = [:]
        for screen in NSScreen.screens {
            guard let displayId = screen.displayId else { continue }
            layoutState.refreshRateByDisplay[displayId] = Monitor.refreshRate(for: displayId)
            backingScales[displayId] = screen.backingScaleFactor
        }
        layoutState.backingScaleByDisplay = backingScales
    }
}
