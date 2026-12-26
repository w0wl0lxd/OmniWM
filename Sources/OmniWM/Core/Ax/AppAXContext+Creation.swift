// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Dispatch
import Foundation

private final class AppAXContextCreationState: @unchecked Sendable {
    private enum State {
        case empty
        case waiting(CheckedContinuation<AppAXContext?, Error>)
        case pending(Result<AppAXContext?, Error>)
        case resumed
    }

    private let lock = NSLock()
    private var state: State = .empty
    private var timeoutTask: Task<Void, Never>?

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        switch state {
        case .pending,
             .resumed:
            return true
        case .empty,
             .waiting:
            return false
        }
    }

    func install(
        _ continuation: CheckedContinuation<AppAXContext?, Error>,
        timeoutTask: Task<Void, Never>
    ) -> Result<AppAXContext?, Error>? {
        lock.lock()
        defer { lock.unlock() }
        switch state {
        case .empty:
            state = .waiting(continuation)
            self.timeoutTask = timeoutTask
            return nil
        case let .pending(result):
            state = .resumed
            timeoutTask.cancel()
            return result
        case .waiting,
             .resumed:
            timeoutTask.cancel()
            return nil
        }
    }

    func takeContinuation(orStore result: Result<AppAXContext?, Error>) -> CheckedContinuation<AppAXContext?, Error>? {
        lock.lock()
        let taskToCancel = timeoutTask
        timeoutTask = nil
        let continuation: CheckedContinuation<AppAXContext?, Error>?
        switch state {
        case .empty:
            state = .pending(result)
            continuation = nil
        case let .waiting(waitingContinuation):
            state = .resumed
            continuation = waitingContinuation
        case .pending,
             .resumed:
            continuation = nil
        }
        lock.unlock()
        taskToCancel?.cancel()
        return continuation
    }

    func cancel() {
        takeContinuation(orStore: .failure(CancellationError()))?.resume(throwing: CancellationError())
    }

    func finishWithTimeout() {
        takeContinuation(orStore: .success(nil))?.resume(returning: nil)
    }
}

extension AppAXContext {
    @MainActor
    static func createContext(
        _ nsApp: NSRunningApplication,
        pid: pid_t,
        generation: UInt64
    ) async throws -> AppAXContext? {
        try Task.checkCancellation()
        let callbackGeneration = appAXCallbackGenerationRegistry
            .reserveCallbackGeneration(serviceGeneration: generation)
        guard let callbackGeneration else { return nil }

        let state = AppAXContextCreationState()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timeoutTask = Task {
                    do {
                        try await Task.sleep(for: .seconds(2))
                    } catch {
                        return
                    }
                    state.finishWithTimeout()
                }
                if let pendingResult = state.install(continuation, timeoutTask: timeoutTask) {
                    continuation.resume(with: pendingResult)
                    return
                }
                AppAXContextRegistry.workerLifetime.started(callbackGeneration)
                startWorkerThread(
                    nsApp: nsApp,
                    pid: pid,
                    generation: generation,
                    callbackGeneration: callbackGeneration,
                    state: state
                )
            }
        } onCancel: {
            state.cancel()
        }
    }

    @MainActor
    private static func startWorkerThread(
        nsApp: NSRunningApplication,
        pid: pid_t,
        generation: UInt64,
        callbackGeneration: UInt64,
        state: AppAXContextCreationState
    ) {
        let thread = Thread {
            $appThreadToken.withValue(AppThreadToken(pid: pid)) {
                runWorkerLoop(
                    nsApp: nsApp,
                    pid: pid,
                    generation: generation,
                    callbackGeneration: callbackGeneration,
                    state: state
                )
            }
            scheduleOnMainRunLoop { AppAXContextRegistry.workerLifetime.finished(callbackGeneration) }
        }
        thread.name = "OmniWM-AX-\(nsApp.bundleIdentifier ?? "pid:\(pid)")"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private nonisolated static func runWorkerLoop(
        nsApp: NSRunningApplication,
        pid: pid_t,
        generation: UInt64,
        callbackGeneration: UInt64,
        state: AppAXContextCreationState
    ) {
        let axApp = AXUIElementCreateApplication(pid)
        let (observer, focusObserver) = installContextObservers(pid: pid, axApp: axApp)
        let restore = AppAXEnhancedUIRestore()
        let guardedAxApp = ThreadGuardedValue(AppAXEnhancedUISession(axApp, restore: restore))
        let guardedWindows = ThreadGuardedValue([Int: AXUIElement]())
        let guardedObserver = ThreadGuardedValue(observer)
        let guardedFocusedWindowObserver = ThreadGuardedValue(focusObserver)
        let guardedSubscribedWindows = ThreadGuardedValue([Int: AppAXWindowSubscription]())
        let guardedPendingNotificationRemovals = ThreadGuardedValue([AppAXPendingNotificationRemoval]())

        if state.isFinished {
            AppAXContextShutdown(
                state: AppAXWindowOperationState(
                    windows: guardedWindows,
                    windowBindingEpoch: LockedGenerationEpoch(),
                    axObserver: guardedObserver,
                    subscribedWindows: guardedSubscribedWindows,
                    pendingNotificationRemovals: guardedPendingNotificationRemovals
                ),
                axApp: guardedAxApp,
                focusedWindowObserver: guardedFocusedWindowObserver
            ).perform()
            return
        }

        let observerCallbackKey = observer.map(axCallbackObserverKey)
        let focusedWindowObserverCallbackKey = focusObserver.map(axCallbackObserverKey)
        let port = NSMachPort()
        RunLoop.current.add(port, forMode: .default)
        defer { port.invalidate() }

        let runLoop = CFRunLoopGetCurrent()
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
            nonisolated(unsafe) let currentThread = Thread.current
            scheduleOnMainRunLoop {
                let context = AppAXContext(
                    nsApp,
                    pid: pid,
                    guardedAxApp,
                    enhancedUIRestore: restore,
                    guardedWindows,
                    guardedObserver,
                    guardedFocusedWindowObserver,
                    guardedSubscribedWindows,
                    guardedPendingNotificationRemovals,
                    observerCallbackKey,
                    focusedWindowObserverCallbackKey,
                    callbackGeneration,
                    currentThread
                )
                completeContextCreation(context, state: state, generation: generation)
            }
        }
        CFRunLoopWakeUp(runLoop)
        CFRunLoopRun()
    }

    private nonisolated static func installContextObservers(
        pid: pid_t,
        axApp: AXUIElement
    ) -> (AXObserver?, AXObserver?) {
        var observer: AXObserver?
        if AXObserverCreate(pid, axWindowNotificationCallback, &observer) != .success {
            FallbackFiringRecorder.shared.note(.ax, "observerCreateFailed")
        }

        if let obs = observer {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(obs), .defaultMode)
        } else {
            FallbackFiringRecorder.shared.note(.ax, "observerRunLoopSourceSkipped")
        }

        var focusObserver: AXObserver?
        if AXObserverCreate(pid, axApplicationNotificationCallback, &focusObserver) != .success {
            FallbackFiringRecorder.shared.note(.ax, "focusObserverCreateFailed")
        }

        if let focusObs = focusObserver {
            if AXObserverAddNotification(
                focusObs,
                axApp,
                kAXFocusedWindowChangedNotification as CFString,
                nil
            ) != .success {
                FallbackFiringRecorder.shared.note(.ax, "focusedWindowSubscribeFailed")
            }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(focusObs), .defaultMode)
        } else {
            FallbackFiringRecorder.shared.note(.ax, "focusObserverRunLoopSourceSkipped")
        }

        return (observer, focusObserver)
    }

    nonisolated static func setTitleNotifications(
        _ enabled: Bool,
        app: ThreadGuardedValue<AppAXEnhancedUISession>,
        observer: ThreadGuardedValue<AXObserver?>
    ) {
        guard let observer = observer.valueIfExists.flatMap({ $0 }),
              let app = app.valueIfExists?.element else { return }
        let notification = kAXTitleChangedNotification as CFString
        guard enabled else {
            _ = AXObserverRemoveNotification(observer, app, notification)
            appAXTitleEventThrottle.removeAll(observerKey: axCallbackObserverKey(observer))
            return
        }
        let result = AXObserverAddNotification(observer, app, notification, nil)
        if result != .success, result != .notificationUnsupported {
            FallbackFiringRecorder.shared.note(.ax, "titleChangedSubscribeFailed")
        }
    }

    private static func completeContextCreation(
        _ context: AppAXContext,
        state: AppAXContextCreationState,
        generation: UInt64
    ) {
        guard let continuation = state.takeContinuation(orStore: .success(nil)) else {
            context.destroy()
            return
        }

        guard context.registerCallbacks(serviceGeneration: generation) else {
            context.destroy()
            continuation.resume(returning: nil)
            return
        }
        WindowAdmissionTrace.record(
            .init(
                action: .endpointCreated,
                pid: context.pid,
                bundleId: context.nsApp.bundleIdentifier,
                callbackGeneration: context.callbackGeneration
            )
        )
        continuation.resume(returning: context)
    }
}
