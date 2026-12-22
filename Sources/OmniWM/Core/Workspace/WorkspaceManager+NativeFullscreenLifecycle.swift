// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Foundation
import ObjectiveC

@MainActor
private final class NativeFullscreenTimeoutPowerObserver {
    private weak var manager: WorkspaceManager?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var lockObserver: NSObjectProtocol?
    private var unlockObserver: NSObjectProtocol?
    private var trackedTasks: [WindowToken: Task<Void, Never>] = [:]
    private(set) var isSuspended = false

    init(manager: WorkspaceManager) {
        self.manager = manager
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        sleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.suspend()
            }
        }
        wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resume()
            }
        }
        let dnc = DistributedNotificationCenter.default()
        lockObserver = dnc.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.suspend()
            }
        }
        unlockObserver = dnc.addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resume()
            }
        }
    }

    isolated deinit {
        for task in trackedTasks.values {
            task.cancel()
        }
        trackedTasks.removeAll()
        invalidate()
    }

    func trackTask(_ task: Task<Void, Never>, for originalToken: WindowToken) {
        trackedTasks[originalToken] = task
    }

    func removeTask(for originalToken: WindowToken) {
        trackedTasks.removeValue(forKey: originalToken)
    }

    func removeAllTasks() {
        trackedTasks.removeAll()
    }

    func suspend() {
        isSuspended = true
        manager?.cancelNativeFullscreenTransitionTimeouts()
    }

    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        manager?.resumeNativeFullscreenTransitionTimeouts()
    }

    func resumeWithoutRecursion() {
        isSuspended = false
    }

    func invalidate() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        if let sleepObserver {
            workspaceCenter.removeObserver(sleepObserver)
            self.sleepObserver = nil
        }
        if let wakeObserver {
            workspaceCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        let dnc = DistributedNotificationCenter.default()
        if let lockObserver {
            dnc.removeObserver(lockObserver)
            self.lockObserver = nil
        }
        if let unlockObserver {
            dnc.removeObserver(unlockObserver)
            self.unlockObserver = nil
        }
    }
}

@MainActor
private var nativeFullscreenTimeoutPowerObserverAssociatedKey: UInt8 = 0

extension WorkspaceManager {
    private static let nativeFullscreenTransitionTimeout: Duration = .seconds(10)

    private var currentNativeFullscreenTimeoutPowerObserver: NativeFullscreenTimeoutPowerObserver? {
        get {
            objc_getAssociatedObject(
                self,
                &nativeFullscreenTimeoutPowerObserverAssociatedKey
            ) as? NativeFullscreenTimeoutPowerObserver
        }
        set {
            objc_setAssociatedObject(
                self,
                &nativeFullscreenTimeoutPowerObserverAssociatedKey,
                newValue,
                .OBJC_ASSOCIATION_RETAIN_NONATOMIC
            )
        }
    }

    private func ensureNativeFullscreenTimeoutPowerObserver() -> NativeFullscreenTimeoutPowerObserver {
        if let existing = currentNativeFullscreenTimeoutPowerObserver {
            return existing
        }
        let observer = NativeFullscreenTimeoutPowerObserver(manager: self)
        currentNativeFullscreenTimeoutPowerObserver = observer
        return observer
    }

    private func teardownNativeFullscreenTimeoutPowerObserverIfIdle() {
        guard let observer = currentNativeFullscreenTimeoutPowerObserver,
              !observer.isSuspended,
              nativeFullscreenTransitionTimeoutTasks.isEmpty,
              !hasPendingNativeFullscreenTransition
        else { return }
        observer.invalidate()
        currentNativeFullscreenTimeoutPowerObserver = nil
    }

    func suspendNativeFullscreenTransitionTimeouts() {
        ensureNativeFullscreenTimeoutPowerObserver().suspend()
    }

    var isAppFullscreenActive: Bool {
        nativeFullscreenRecordsByOriginalToken.values.contains { $0.transition == .suspended }
    }

    var hasNativeFullscreenLifecycleContext: Bool {
        !nativeFullscreenRecordsByOriginalToken.isEmpty
    }

    var hasPendingNativeFullscreenTransition: Bool {
        nativeFullscreenRecordsByOriginalToken.values.contains { $0.transition.isPending }
    }

    func hasPendingNativeFullscreenTransition(for token: WindowToken) -> Bool {
        nativeFullscreenRecord(for: token)?.transition.isPending == true
    }

    func hasPendingNativeFullscreenTransition(in workspaceId: WorkspaceDescriptor.ID) -> Bool {
        nativeFullscreenRecordsByOriginalToken.values.contains {
            $0.workspaceId == workspaceId && $0.transition.isPending
        }
    }

    var activeNativeFullscreenFocusOwnerToken: WindowToken? {
        guard let token = externalFocusToken,
              let record = nativeFullscreenRecord(for: token),
              record.currentToken == token,
              record.transition != .enterRequested,
              isNativeFullscreenSuspended(token)
        else {
            return nil
        }
        return token
    }

    @discardableResult
    func selectNativeFullscreenPlaceholder(
        _ token: WindowToken,
        in workspaceId: WorkspaceDescriptor.ID,
        onMonitor monitorId: Monitor.ID? = nil
    ) -> Bool {
        guard showsNativeFullscreenPlaceholder(for: token),
              nativeFullscreenRecord(for: token)?.workspaceId == workspaceId
        else {
            return false
        }
        let normalizedMonitorId = monitorId.flatMap { self.monitor(byId: $0)?.id } ?? self.monitorId(for: workspaceId)
        var changed = rememberFocus(token, in: workspaceId)
        if let normalizedMonitorId {
            changed = updateInteractionMonitor(normalizedMonitorId, preservePrevious: true, notify: false) || changed
        }
        changed = applyFocusReconcileEvent(
            .nativeFullscreenPlaceholderSelected(
                token: token,
                workspaceId: workspaceId,
                source: .workspaceManager
            )
        ) || changed
        if changed {
            notifySessionStateChanged()
        }
        return changed
    }

    var nativeFullscreenTransitionTimeoutCount: Int {
        nativeFullscreenTransitionTimeoutTasks.count
    }

    func cancelNativeFullscreenTransitionTimeouts() {
        for (originalToken, task) in nativeFullscreenTransitionTimeoutTasks {
            task.cancel()
            NativeFullscreenPlaceholderTrace.record(
                NativeFullscreenPlaceholderTrace.makeRecord(
                    .deadlineCancelled,
                    originalToken: originalToken
                )
            )
        }
        nativeFullscreenTransitionTimeoutTasks.removeAll()
        currentNativeFullscreenTimeoutPowerObserver?.removeAllTasks()
        teardownNativeFullscreenTimeoutPowerObserverIfIdle()
    }

    func resumeNativeFullscreenTransitionTimeouts() {
        currentNativeFullscreenTimeoutPowerObserver?.resumeWithoutRecursion()
        for record in nativeFullscreenRecordsByOriginalToken.values where record.transition.isPending {
            updateNativeFullscreenTransitionTimeout(for: record)
        }
        teardownNativeFullscreenTimeoutPowerObserverIfIdle()
    }

    func updateNativeFullscreenTransitionTimeout(for record: NativeFullscreenRecord) {
        cancelNativeFullscreenTransitionTimeout(originalToken: record.originalToken)
        guard record.transition.isPending else {
            teardownNativeFullscreenTimeoutPowerObserverIfIdle()
            return
        }
        let powerObserver = ensureNativeFullscreenTimeoutPowerObserver()
        guard !powerObserver.isSuspended else { return }
        let originalToken = record.originalToken
        let generation = record.transitionGeneration
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.nativeFullscreenTransitionTimeout)
            guard let self, !Task.isCancelled else { return }
            _ = self.postNativeFullscreenTransitionExpiry(
                originalToken: originalToken,
                generation: generation
            )
        }
        nativeFullscreenTransitionTimeoutTasks[originalToken] = task
        powerObserver.trackTask(task, for: originalToken)
        NativeFullscreenPlaceholderTrace.record(
            NativeFullscreenPlaceholderTrace.makeRecord(
                .deadlineScheduled,
                originalToken: originalToken,
                currentToken: record.currentToken,
                workspaceId: record.workspaceId,
                transition: .init(record.transition),
                generation: generation
            )
        )
    }

    @discardableResult
    func postNativeFullscreenTransitionExpiry(originalToken: WindowToken, generation: Int) -> Bool {
        guard let record = nativeFullscreenRecordsByOriginalToken[originalToken],
              record.transitionGeneration == generation
        else {
            return false
        }
        nativeFullscreenTransitionTimeoutTasks.removeValue(forKey: originalToken)
        currentNativeFullscreenTimeoutPowerObserver?.removeTask(for: originalToken)
        NativeFullscreenPlaceholderTrace.record(
            NativeFullscreenPlaceholderTrace.makeRecord(
                .deadlineFired,
                originalToken: originalToken,
                currentToken: record.currentToken,
                workspaceId: record.workspaceId,
                transition: .init(record.transition),
                generation: generation
            )
        )
        return EventIntake.post(
            .nativeFullscreenTransitionExpired(
                originalToken: originalToken,
                generation: generation
            )
        )
    }

    func cancelNativeFullscreenTransitionTimeout(originalToken: WindowToken) {
        guard let task = nativeFullscreenTransitionTimeoutTasks.removeValue(forKey: originalToken) else {
            currentNativeFullscreenTimeoutPowerObserver?.removeTask(for: originalToken)
            teardownNativeFullscreenTimeoutPowerObserverIfIdle()
            return
        }
        task.cancel()
        currentNativeFullscreenTimeoutPowerObserver?.removeTask(for: originalToken)
        NativeFullscreenPlaceholderTrace.record(
            NativeFullscreenPlaceholderTrace.makeRecord(
                .deadlineCancelled,
                originalToken: originalToken
            )
        )
        teardownNativeFullscreenTimeoutPowerObserverIfIdle()
    }
}

extension WorkspaceNativeFullscreenTransition {
    fileprivate var isPending: Bool {
        self == .enterRequested || self == .exitRequested
    }
}
