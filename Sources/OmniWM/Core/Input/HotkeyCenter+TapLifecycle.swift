// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation

@MainActor
struct HotkeyTapLifecycle {
    struct Blocks: OptionSet {
        let rawValue: UInt8

        static let systemSleep = Blocks(rawValue: 1 << 0)
        static let screenLock = Blocks(rawValue: 1 << 1)
        static let inactiveSession = Blocks(rawValue: 1 << 2)
    }

    static let secureInputPollInterval: Duration = .milliseconds(250)

    var blocks: Blocks = []
    var isSecureInputObserved: () -> Bool = { false }
    var secureInputRecovery: Task<Void, Never>?
    var sessionNotifications = NSWorkspace.shared.notificationCenter
    var sessionObservers: [any NSObjectProtocol] = []
}

extension HotkeyCenter {
    var isEventTapBlocked: Bool {
        !tapLifecycle.blocks.isEmpty || isSecureInputActive
    }

    func setEventTapBlock(_ block: HotkeyTapLifecycle.Blocks, active: Bool) {
        if active {
            tapLifecycle.blocks.insert(block)
        } else {
            tapLifecycle.blocks.remove(block)
        }
        resetTransientInputState()
    }

    func beginTapLifecycle() {
        tapLifecycle.blocks.formIntersection(.screenLock)
        tapLifecycle.sessionObservers = [
            (NSWorkspace.sessionDidResignActiveNotification, true),
            (NSWorkspace.sessionDidBecomeActiveNotification, false)
        ].map { name, isInactive in
            tapLifecycle.sessionNotifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setEventTapBlock(.inactiveSession, active: isInactive)
                }
            }
        }
    }

    func endTapLifecycle() {
        cancelSecureInputRecovery()
        for observer in tapLifecycle.sessionObservers {
            tapLifecycle.sessionNotifications.removeObserver(observer)
        }
        tapLifecycle.sessionObservers.removeAll()
    }

    func scheduleSecureInputRecovery() {
        guard tapLifecycle.secureInputRecovery == nil, !tapLifecycle.isSecureInputObserved() else { return }
        let sleep = keyboardModeSleep
        tapLifecycle.secureInputRecovery = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await sleep(HotkeyTapLifecycle.secureInputPollInterval)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                if isSecureInputActive, !tapLifecycle.isSecureInputObserved() { continue }
                tapLifecycle.secureInputRecovery = nil
                updateEventTapEnablement()
                return
            }
        }
    }

    func cancelSecureInputRecovery() {
        tapLifecycle.secureInputRecovery?.cancel()
        tapLifecycle.secureInputRecovery = nil
    }
}
