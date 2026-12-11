// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import QuartzCore

@MainActor
final class LaunchOverlayController {
    private var panels: [LaunchOverlayPanel] = []
    private var completion: (() -> Void)?
    private var finishTask: Task<Void, Never>?
    private var screenObserver: NSObjectProtocol?
    private var didFinish = false

    isolated deinit {
        teardownPanels()
    }

    static func shouldPlay(playedVersion: String?, currentVersion: String, animationsEnabled: Bool) -> Bool {
        animationsEnabled && playedVersion != currentVersion
    }

    func play(runtimeState: RuntimeStateStore, animationsEnabled: Bool, completion: @escaping () -> Void) {
        let version = OmniWMBuildInfo.version
        let isDue = Self.shouldPlay(
            playedVersion: runtimeState.launchOverlayPlayedVersion,
            currentVersion: version,
            animationsEnabled: animationsEnabled
        )
        let screens = isDue ? Array(NSScreen.screens.prefix(1)) : []
        if !screens.isEmpty {
            runtimeState.launchOverlayPlayedVersion = version
        }
        play(screens: screens, completion: completion)
    }

    func play(screens: [NSScreen], completion: @escaping () -> Void) {
        guard !didFinish else { return }
        self.completion = completion
        let validScreens = screens.filter { screen in
            screen.frame.origin.x.isFinite && screen.frame.origin.y.isFinite
                && screen.frame.size.hasFinitePositiveDimensions()
        }
        guard !validScreens.isEmpty else {
            finish()
            return
        }

        for (index, screen) in validScreens.enumerated() {
            let panel = LaunchOverlayPanel(screen: screen)
            OwnedWindowRegistry.shared.register(
                panel,
                surfaceId: "launch-overlay-\(index)-\(screen.displayId ?? 0)",
                policy: SurfacePolicy(
                    kind: .launchOverlay,
                    hitTestPolicy: .passthrough,
                    capturePolicy: .excluded,
                    suppressesManagedFocusRecovery: false
                )
            )
            panel.orderFrontRegardless()
            panels.append(panel)
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.finish()
            }
        }
        let startTime = CACurrentMediaTime()
        for panel in panels {
            panel.startAnimation(at: startTime)
        }

        finishTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(LaunchOverlayView.totalDuration))
            guard !Task.isCancelled else { return }
            self?.finish()
        }
    }

    func cancel() {
        finish()
    }

    private func teardownPanels() {
        finishTask?.cancel()
        finishTask = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        for panel in panels {
            panel.teardown()
            OwnedWindowRegistry.shared.unregister(panel)
            panel.orderOut(nil)
            panel.close()
        }
        panels.removeAll()
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        teardownPanels()
        let completion = completion
        self.completion = nil
        completion?()
    }
}
