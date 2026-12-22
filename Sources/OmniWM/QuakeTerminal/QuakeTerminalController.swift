// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Cocoa
import GhosttyKit

enum QuakeTerminalRestoreTarget: Equatable {
    case managed(WindowToken)
    case external(KeyboardFocusTarget)
}

@MainActor
final class QuakeTerminalController: NSObject {
    private enum HideBehavior { case restoreLatestTarget, preserveCurrentFocus }

    private(set) var window: QuakeTerminalWindow?
    private var containerView: NSView?
    private let tabs = QuakeTerminalTabs()
    private var surfaceView: GhosttySurfaceView? {
        tabs.surfaceView
    }

    private let surfaceID = "quake-terminal"
    private(set) var visible: Bool = false
    private var restoreTarget: QuakeTerminalRestoreTarget?
    private var pendingRestoreTarget: QuakeTerminalRestoreTarget?
    private var activeScreen: NSScreen?
    private var presentedWithCustomFrame: Bool = false
    private var presentationGeneration: UInt64 = 0
    private var isHandlingResize: Bool = false
    private let animator: QuakeTerminalAnimator
    private let settings: SettingsStore
    private let background: QuakeTerminalBackground
    let clipboardPrompts = QuakeClipboardPromptCoordinator()
    let ghosttyRuntime: QuakeGhosttyRuntime
    private let surfaceCoordinator = SurfaceCoordinator.shared
    private let captureRestoreTarget: @MainActor () -> QuakeTerminalRestoreTarget?
    private let restoreFocusTarget: @MainActor (QuakeTerminalRestoreTarget) -> Void
    private let isWindowFocused: @MainActor (NSWindow) -> Bool
    private let focusedWindowScreenProvider: @MainActor () -> NSScreen?
    private let topBarBottomProvider: @MainActor (NSScreen) -> CGFloat?
    private let targetScreenOverrideForTests: (@MainActor () -> NSScreen?)?
    private let isAppActiveWithoutKeyWindow: @MainActor () -> Bool

    init(
        settings: SettingsStore,
        motionPolicy: MotionPolicy,
        captureRestoreTarget: @escaping @MainActor () -> QuakeTerminalRestoreTarget? = { nil },
        restoreFocusTarget: @escaping @MainActor (QuakeTerminalRestoreTarget) -> Void = { _ in },
        isWindowFocused: @escaping @MainActor (NSWindow) -> Bool = { $0.isKeyWindow },
        focusedWindowScreenProvider: @escaping @MainActor () -> NSScreen? = { nil },
        topBarBottomProvider: @escaping @MainActor (NSScreen) -> CGFloat? = { _ in nil },
        isAppActiveWithoutKeyWindow: @escaping @MainActor () -> Bool = { NSApp.isActive && NSApp.keyWindow == nil },
        targetScreenOverrideForTests: (@MainActor () -> NSScreen?)? = nil,
        ghosttyConfigBuilder: QuakeGhosttyConfigBuilder = QuakeGhosttyConfigBuilder()
    ) {
        self.settings = settings
        animator = QuakeTerminalAnimator(settings: settings, motionPolicy: motionPolicy)
        ghosttyRuntime = QuakeGhosttyRuntime(settings: settings, configBuilder: ghosttyConfigBuilder)
        background = QuakeTerminalBackground(settings: settings)
        self.captureRestoreTarget = captureRestoreTarget
        self.restoreFocusTarget = restoreFocusTarget
        self.isWindowFocused = isWindowFocused
        self.focusedWindowScreenProvider = focusedWindowScreenProvider
        self.topBarBottomProvider = topBarBottomProvider
        self.isAppActiveWithoutKeyWindow = isAppActiveWithoutKeyWindow
        self.targetScreenOverrideForTests = targetScreenOverrideForTests
        super.init()
        tabs.connect(
            makeSurfaceView: { [weak self] in self?.createSurfaceView() },
            onLastTabClosed: { [weak self] in
                guard let self, self.visible else { return }
                self.animateOut()
            }
        )
        clipboardPrompts.attach(to: self)
    }

    isolated deinit {
        cleanup()
    }

    func setup() {
        guard ghosttyRuntime.startIfNeeded(for: self) else { return }
        createWindow()
    }

    func prepareWindowForTests() {
        guard window == nil else { return }
        createWindow()
    }

    func cleanup() {
        presentationGeneration &+= 1
        ghosttyRuntime.stopAppearanceSync()
        clipboardPrompts.cancelActivePrompt()
        tabs.removeAll()
        ghosttyRuntime.releaseAppAndConfiguration()
        animator.stopAnimations(on: window)
        surfaceCoordinator.unregister(id: surfaceID)
        window?.close()
        window = nil
        background.reset()
        containerView = nil
        resetPresentationState()
    }

    func reloadOpacityConfig() {
        ghosttyRuntime.reloadConfiguration(for: self)
    }

    func prepareForGhosttyConfigurationUpdate() {
        if settings.quakeTerminal.backgroundEffect != .standardBlur {
            background.applyBlurRadius(
                QuakeTerminalAppearancePolicy.disabledBackgroundBlurRadius,
                to: window
            )
        }
    }

    func reloadBackgroundBlur() {
        reconcileBackgroundEffect()
    }

    func updateGhosttyAppearance(_ appearance: QuakeGhosttyAppearance?, deferred: Bool = false) {
        guard background.updateAppearance(appearance) else { return }
        if deferred {
            DispatchQueue.main.async { [weak self] in
                self?.reconcileBackgroundEffect()
            }
        } else {
            reconcileBackgroundEffect()
        }
    }

    private func reconcileBackgroundEffect() {
        background.reconcile(in: containerView, window: window)
    }

    func applyGeometryToVisibleWindow() {
        guard let window, visible else { return }
        let wasAnimatingIn = window.isAnimating
        animator.stopAnimations(on: window)
        let screen = targetScreen()
        activeScreen = screen
        window.alphaValue = 1
        window.level = .floating
        window.allowsUnconstrainedFrame = true
        if let customFrame = customFrameForShow(on: screen) {
            presentedWithCustomFrame = true
            window.setFrame(customFrame, display: true)
        } else {
            presentedWithCustomFrame = false
            QuakeTerminalPlacement(
                position: settings.quakeTerminal.position,
                on: screen,
                widthPercent: settings.quakeTerminal.widthPercent,
                heightPercent: settings.quakeTerminal.heightPercent,
                topBarBottom: topBarBottomProvider(screen)
            ).setFinal(in: window)
        }
        window.allowsUnconstrainedFrame = false
        if wasAnimatingIn {
            finishWindowIn(window, generation: presentationGeneration)
        } else {
            tabs.refreshSurfacesForCurrentScreen()
        }
    }

    private func createWindow() {
        let win = QuakeTerminalWindow()
        win.delegate = self
        win.safeFrameProvider = { [weak self] screen in
            QuakeTerminalPlacement.safePlacementFrame(on: screen, topBarBottom: self?.topBarBottomProvider(screen))
        }
        self.window = win
        surfaceCoordinator.register(
            window: win,
            id: surfaceID,
            policy: SurfacePolicy(
                kind: .quake,
                hitTestPolicy: .interactive,
                capturePolicy: .included,
                suppressesManagedFocusRecovery: true
            )
        )
        let container = NSView(frame: win.contentView?.bounds ?? .zero)
        container.autoresizingMask = [.width, .height]
        win.contentView = container
        self.containerView = container
        tabs.attach(to: win, container: container)
        reconcileBackgroundEffect()
    }

    private func createSurfaceView(launch: LauncherLaunchRequest? = nil) -> GhosttySurfaceView? {
        guard let view = ghosttyRuntime.makeSurfaceView(for: self, launch: launch, hasSurfaces: !tabs.isEmpty)
        else { return nil }
        view.onFrameChanged = { [weak self] frame in self?.persistCustomFrame(frame) }
        return view
    }

    func toggle() {
        visible ? animateOut() : animateIn()
    }

    func animateIn() {
        guard let window, !visible else { return }
        presentationGeneration &+= 1
        let generation = presentationGeneration
        restoreTarget = pendingRestoreTarget ?? captureRestoreTarget()
        pendingRestoreTarget = nil
        visible = true
        if tabs.isEmpty { tabs.createTab() }

        let screen = targetScreen()
        activeScreen = screen
        presentedWithCustomFrame = animator.animateIn(
            window: window,
            screen: screen,
            topBarBottom: topBarBottomProvider(screen),
            customFrame: { customFrameForShow(on: screen) },
            orderFront: orderFront,
            completion: { [weak self] phase in
                guard let self,
                      phase == .immediate || (self.visible && self.presentationGeneration == generation)
                else { return }
                self.finishWindowIn(window, generation: generation)
            }
        )
    }

    func animateOut() {
        animateOut(hideBehavior: .restoreLatestTarget)
    }

    func hideForProviderSwitch() {
        presentationGeneration &+= 1
        animator.stopAnimations(on: window)
        clipboardPrompts.cancelActivePrompt()
        resetPresentationState()
        window?.orderOut(nil)
        window?.alphaValue = 1
    }

    private func animateOut(hideBehavior: HideBehavior) {
        guard let window, visible else { return }

        presentationGeneration &+= 1
        let generation = presentationGeneration
        let ownsFocus = isWindowFocused(window)
            || window.attachedSheet != nil
            || clipboardPrompts.hasActivePrompt
            || isAppActiveWithoutKeyWindow()
        clipboardPrompts.cancelActivePrompt()
        pendingRestoreTarget = hideBehavior == .restoreLatestTarget && ownsFocus ? restoreTarget : nil
        restoreTarget = nil
        visible = false
        let screen = activeScreen ?? window.screen ?? targetScreen()
        let useCustomFrame = presentedWithCustomFrame
        animator.animateOut(
            window: window,
            screen: { screen },
            topBarBottom: topBarBottomProvider(screen),
            useCustomFrame: useCustomFrame,
            completion: { [weak self] phase in
                guard let self,
                      phase == .immediate || (!self.visible && self.presentationGeneration == generation)
                else { return }
                self.finishWindowOut(window)
            }
        )
    }
}

extension QuakeTerminalController {
    private func resetPresentationState() {
        restoreTarget = nil
        pendingRestoreTarget = nil
        activeScreen = nil
        presentedWithCustomFrame = false
        visible = false
    }

    private func persistCustomFrame(_ frame: NSRect) {
        guard let customFrame = QuakeTerminalGeometryPolicy.normalizedCustomFrame(frame) else {
            settings.resetQuakeTerminalCustomFrame()
            presentedWithCustomFrame = false
            return
        }

        settings.quakeTerminalUseCustomFrame = true
        settings.quakeTerminalCustomFrame = customFrame
        presentedWithCustomFrame = true
        if let screen = window?.screen {
            activeScreen = screen
        }
    }

    private func finishWindowIn(_ window: NSWindow, generation: UInt64) {
        let quakeWindow = window as? QuakeTerminalWindow
        quakeWindow?.isAnimating = false
        window.alphaValue = 1
        window.level = .floating
        makeWindowKey(window, generation: generation)
        tabs.updateTabBarVisibility()
        tabs.refreshSurfacesForCurrentScreen()

        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.async { [weak self] in
                guard let self,
                      self.visible,
                      self.presentationGeneration == generation,
                      !window.isKeyWindow else { return }
                self.makeWindowKey(window, generation: generation, retries: 10)
            }
        }
    }

    private func finishWindowOut(_ window: NSWindow) {
        let quakeWindow = window as? QuakeTerminalWindow
        quakeWindow?.isAnimating = false
        window.orderOut(nil)
        window.alphaValue = 1
        activeScreen = nil
        presentedWithCustomFrame = false

        if let pendingRestoreTarget {
            self.pendingRestoreTarget = nil
            restoreFocusTarget(pendingRestoreTarget)
        }
    }

    private func makeWindowKey(_ window: NSWindow, generation: UInt64, retries: UInt8 = 0) {
        guard visible, presentationGeneration == generation else { return }
        orderFront(window)

        if let surfaceView {
            window.makeFirstResponder(surfaceView)
        }

        guard !window.isKeyWindow, retries > 0 else { return }

        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25)) { [weak self] in
            self?.makeWindowKey(window, generation: generation, retries: retries - 1)
        }
    }

    private func orderFront(_ window: NSWindow) {
        window.makeKeyAndOrderFront(nil)
        reconcileBackgroundEffect()
    }

    private func customFrameForShow(on screen: NSScreen) -> NSRect? {
        guard settings.quakeTerminalUseCustomFrame else { return nil }
        guard let customFrame = QuakeTerminalGeometryPolicy.normalizedCustomFrame(settings.quakeTerminalCustomFrame)
        else {
            settings.resetQuakeTerminalCustomFrame()
            return nil
        }
        let safeFrame = QuakeTerminalPlacement.safePlacementFrame(
            on: screen,
            topBarBottom: topBarBottomProvider(screen)
        )
        guard QuakeTerminalGeometryPolicy.customFrameFits(customFrame, in: safeFrame) else { return nil }
        return customFrame
    }

    func targetScreen(
        screens: [NSScreen] = NSScreen.screens,
        mainScreen: NSScreen? = NSScreen.main,
        monitors: @autoclosure () -> [Monitor] = Monitor.current()
    ) -> NSScreen {
        if let overridden = targetScreenOverrideForTests?() {
            return overridden
        }
        return QuakeTerminalPlacement.targetScreen(
            settings: settings,
            screens: screens,
            mainScreen: mainScreen,
            monitors: monitors,
            focusedWindowScreenProvider: focusedWindowScreenProvider
        )
    }
}

extension QuakeTerminalController: NSWindowDelegate {
    nonisolated func windowDidResignKey(_ notification: Notification) {
        guard let notificationWindow = notification.object as? NSWindow else { return }
        Task { @MainActor in
            guard notificationWindow === window else { return }
            background.updateKeyStatus(notificationWindow.isKeyWindow)
            guard visible, !notificationWindow.isKeyWindow, window?.attachedSheet == nil else { return }
            let generation = presentationGeneration

            await Task.yield()
            guard visible,
                  presentationGeneration == generation,
                  !notificationWindow.isKeyWindow,
                  window?.attachedSheet == nil else { return }
            restoreTarget = captureRestoreTarget()

            if settings.quakeTerminal.autoHide {
                animateOut(hideBehavior: .preserveCurrentFocus)
            }
        }
    }

    nonisolated func windowDidBecomeKey(_ notification: Notification) {
        guard let notificationWindow = notification.object as? NSWindow else { return }
        Task { @MainActor in
            guard notificationWindow === window else { return }
            background.updateKeyStatus(notificationWindow.isKeyWindow)
        }
    }

    nonisolated func windowDidResize(_ notification: Notification) {
        guard let notificationWindow = notification.object as? NSWindow else { return }
        Task { @MainActor in
            guard notificationWindow == self.window,
                  visible,
                  !isHandlingResize,
                  let window = self.window else { return }
            isHandlingResize = true
            defer { isHandlingResize = false }

            if !window.isAnimating,
               surfaceView?.isInteracting != true,
               !presentedWithCustomFrame
            {
                let screen = activeScreen ?? window.screen ?? targetScreen()
                let position = settings.quakeTerminal.position
                let topBarBottom = topBarBottomProvider(screen)
                window.allowsUnconstrainedFrame = true
                defer { window.allowsUnconstrainedFrame = false }
                let newOrigin = switch position {
                case .top,
                     .bottom,
                     .center:
                    position.centeredOrigin(for: window, on: screen, topBarBottom: topBarBottom)
                case .left,
                     .right:
                    position.verticallyCenteredOrigin(for: window, on: screen, topBarBottom: topBarBottom)
                }
                window.setFrameOrigin(newOrigin)
            }
            tabs.updateTabBarVisibility()
        }
    }
}

extension QuakeTerminalController {
    var launcherSurfaces: [GhosttySurfaceView] {
        tabs.launcherSurfaces
    }

    func handleGhosttyAction(_ action: ghostty_action_s, from view: GhosttySurfaceView) -> Bool {
        tabs.handleGhosttyAction(action, from: view)
    }

    func isActiveSurface(_ view: GhosttySurfaceView) -> Bool {
        surfaceView === view
    }

    func cancelClipboardPrompt(for view: GhosttySurfaceView) {
        clipboardPrompts.cancelPrompt(for: view)
    }

    func surfaceClosed(view closedView: GhosttySurfaceView, processAlive: Bool) {
        guard !processAlive else {
            if visible { animateOut() }
            return
        }
        tabs.surfaceClosed(closedView)
    }

    func launch(_ request: LauncherLaunchRequest) -> Bool {
        setup()
        guard let view = createSurfaceView(launch: request),
              tabs.createTab(surfaceView: view) != nil else { return false }
        if visible {
            window?.makeFirstResponder(view)
            window?.makeKeyAndOrderFront(nil)
        } else {
            animateIn()
        }
        return true
    }
}
