// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

extension WMController {
    var windowSwitcherController: WindowSwitcherController {
        if let windowSwitcherControllerStorage { return windowSwitcherControllerStorage }
        let switcher = WindowSwitcherController(controller: self)
        windowSwitcherControllerStorage = switcher
        return switcher
    }

    var windowActionHandler: WindowActionHandler {
        if let windowActionHandlerStorage {
            return windowActionHandlerStorage
        }
        let handler = WindowActionHandler(controller: self)
        windowActionHandlerStorage = handler
        return handler
    }

    var niriLayoutHandler: NiriLayoutHandler {
        layoutRefreshController.niriHandler
    }

    var dwindleLayoutHandler: DwindleLayoutHandler {
        layoutRefreshController.dwindleHandler
    }

    func handleLockScreenActiveChanged() {
        if !isLockScreenActive { serviceLifecycleManager.externalClaims?.requestApplication() }
        workspaceBarManager.setShellLocked(isLockScreenActive)
        publishPointerEdgeTopology()
        if isLockScreenActive {
            deferredNativeFullscreenFocus = nil
            windowSwitcherControllerStorage?.dismiss()
            hotkeys.setEventTapBlock(.screenLock, active: true)
            layoutRefreshController.suspendForLockScreen()
            workspaceManager.suspendNativeFullscreenTransitionTimeouts()
            resetWorkspaceBarReveal()
            mouseEventHandler.handleInputSuppressionBegan()
        } else {
            hotkeys.setEventTapBlock(.screenLock, active: false)
            layoutRefreshController.awaitPostUnlockTopologySample()
        }
    }

    func makeNativeFullscreenPlaceholderManager() -> NativeFullscreenPlaceholderManager {
        let manager = NativeFullscreenPlaceholderManager()
        manager.appInfoCache = appInfoCache
        manager.onActivate = { [weak self] originalToken in
            self?.activateNativeFullscreenPlaceholder(originalToken)
        }
        return manager
    }

    func makeWorkspaceBarRevealMonitor() -> WorkspaceBarRevealMonitor {
        let monitor = WorkspaceBarRevealMonitor()
        monitor.onRevealChanged = { [weak self] revealed in
            self?.setWorkspaceBarRevealHeld(revealed)
        }
        return monitor
    }

    func makeQuakeTerminalController() -> QuakeTerminalController {
        QuakeTerminalController(
            settings: settings,
            motionPolicy: motionPolicy,
            captureRestoreTarget: { [weak self] in
                guard let self else { return nil }
                return self.captureQuakeTerminalRestoreTarget()
            },
            restoreFocusTarget: { [weak self] target in
                self?.restoreQuakeTerminalFocus(to: target)
            },
            focusedWindowScreenProvider: { [weak self] in
                self?.focusedManagedWindowScreenForQuakeTerminal()
            }
        )
    }
}
