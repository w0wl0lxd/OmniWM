// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics
import Foundation

@MainActor
final class LockScreenObserver {
    static let lockScreenAppBundleId = "com.apple.loginwindow"

    enum LockState {
        case unlocked
        case locked
        case transitioning
    }

    private enum ObserverEvent: Sendable {
        case locked
        case unlocked
        case appActivated(bundleId: String?)
    }

    private(set) var state: LockState = .unlocked

    var onLockDetected: (() -> Void)?
    var onUnlockDetected: (() -> Void)?
    var screenLockedProvider: @MainActor () -> Bool? = {
        LockScreenObserver.currentSessionScreenIsLocked()
    }

    private var activationObserver: NSObjectProtocol?
    private var screenLockObserver: NSObjectProtocol?
    private var screenUnlockObserver: NSObjectProtocol?
    private var unlockTransitionTask: Task<Void, Never>?
    private var screenIsLocked = false
    private var observerGeneration = 0
    private var transitionGeneration = 0

    init() {}

    isolated deinit {
        cleanup()
    }

    static func currentSessionScreenIsLocked() -> Bool? {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
        return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    func start() {
        guard screenLockObserver == nil else { return }
        observerGeneration &+= 1
        setupObservers(generation: observerGeneration)
        guard let isLocked = screenLockedProvider() else { return }
        if isLocked {
            handleLockEvent()
        } else {
            handleUnlockEvent()
        }
    }

    func stop() {
        cleanup()
    }

    private func setupObservers(generation: Int) {
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.enqueueObserverEvent(.appActivated(bundleId: app?.bundleIdentifier), generation: generation)
        }

        let dnc = DistributedNotificationCenter.default()

        screenLockObserver = dnc.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.enqueueObserverEvent(.locked, generation: generation)
        }

        screenUnlockObserver = dnc.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.enqueueObserverEvent(.unlocked, generation: generation)
        }
    }

    @discardableResult
    private nonisolated func enqueueObserverEvent(_ event: ObserverEvent, generation: Int) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            guard let self, generation == observerGeneration else { return }
            switch event {
            case .locked:
                handleLockEvent()
            case .unlocked:
                handleUnlockNotification()
            case let .appActivated(bundleId):
                reconcileSessionLock(activatedBundleId: bundleId)
            }
        }
    }

    @discardableResult
    func enqueueLockEventForTests() -> Task<Void, Never> {
        enqueueObserverEvent(.locked, generation: observerGeneration)
    }

    @discardableResult
    func enqueueUnlockEventForTests() -> Task<Void, Never> {
        enqueueObserverEvent(.unlocked, generation: observerGeneration)
    }

    @discardableResult
    func enqueueAppActivatedForTests(bundleId: String?) -> Task<Void, Never> {
        enqueueObserverEvent(.appActivated(bundleId: bundleId), generation: observerGeneration)
    }

    private func reconcileSessionLock(activatedBundleId: String? = nil) {
        let sessionLocked = screenLockedProvider()
            ?? (activatedBundleId == Self.lockScreenAppBundleId ? true : nil)
        guard let sessionLocked, sessionLocked != screenIsLocked else { return }
        if sessionLocked {
            handleLockEvent()
        } else {
            handleUnlockEvent()
        }
    }

    private func handleLockEvent() {
        screenIsLocked = true
        guard state != .locked else { return }
        transitionGeneration &+= 1
        unlockTransitionTask?.cancel()
        unlockTransitionTask = nil
        state = .locked
        onLockDetected?()
    }

    private func handleUnlockNotification() {
        guard state == .unlocked, !screenIsLocked, screenLockedProvider() != true else {
            handleUnlockEvent()
            return
        }
        // The matching lock notification never arrived, so the post-unlock work is still due.
        beginUnlockTransition()
    }

    func handleUnlockEvent() {
        screenIsLocked = false
        guard state == .locked else { return }
        beginUnlockTransition()
    }

    private func beginUnlockTransition() {
        transitionGeneration &+= 1
        let generation = transitionGeneration
        state = .transitioning
        onUnlockDetected?()

        unlockTransitionTask?.cancel()
        unlockTransitionTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch { return }
            guard let self, !Task.isCancelled else { return }
            if state == .transitioning, generation == transitionGeneration {
                state = .unlocked
            }
            if generation == transitionGeneration {
                unlockTransitionTask = nil
            }
        }
    }

    @discardableResult
    func reconcileSessionLockIfStarted() -> Bool {
        guard screenLockObserver != nil else { return screenIsLocked }
        reconcileSessionLock()
        return screenIsLocked
    }

    func isFrontmostAppLockScreen() -> Bool {
        screenIsLocked
    }

    func cleanup() {
        observerGeneration &+= 1
        transitionGeneration &+= 1
        unlockTransitionTask?.cancel()
        unlockTransitionTask = nil
        if state == .transitioning {
            state = .unlocked
        }
        if let observer = activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            activationObserver = nil
        }
        let dnc = DistributedNotificationCenter.default()
        if let observer = screenLockObserver {
            dnc.removeObserver(observer)
            screenLockObserver = nil
        }
        if let observer = screenUnlockObserver {
            dnc.removeObserver(observer)
            screenUnlockObserver = nil
        }
    }
}
