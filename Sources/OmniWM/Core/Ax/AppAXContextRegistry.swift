// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Dispatch
import Foundation

@MainActor
enum AppAXContextRegistry {
    @MainActor
    private final class InFlightCreation {
        let generation: UInt64
        let nsApp: NSRunningApplication
        var task: Task<Void, Never>?
        private var waiters: [UInt64: CheckedContinuation<AppAXContext?, Error>] = [:]
        private var nextWaiterId: UInt64 = 1
        private(set) var finishedResult: Result<AppAXContext?, Error>?

        init(generation: UInt64, nsApp: NSRunningApplication) {
            self.generation = generation
            self.nsApp = nsApp
        }

        func reserveWaiterId() -> UInt64 {
            let id = nextWaiterId
            nextWaiterId &+= 1
            return id
        }

        func attachWaiter(_ id: UInt64, continuation: CheckedContinuation<AppAXContext?, Error>) {
            if let finishedResult {
                continuation.resume(with: finishedResult)
                return
            }
            waiters[id] = continuation
        }

        func cancelWaiter(_ id: UInt64) -> Bool {
            guard let continuation = waiters.removeValue(forKey: id) else {
                return false
            }
            continuation.resume(throwing: CancellationError())
            return waiters.isEmpty
        }

        var hasWaiters: Bool {
            !waiters.isEmpty
        }

        func finish(with result: Result<AppAXContext?, Error>) {
            guard finishedResult == nil else { return }
            finishedResult = result
            let pending = waiters
            waiters.removeAll()
            for continuation in pending.values {
                continuation.resume(with: result)
            }
        }
    }

    static let workerLifetime = AppAXWorkerLifetime()
    private(set) static var contexts: [pid_t: AppAXContext] = [:]
    private static var macOSHiddenPIDs: Set<pid_t> = []
    private static var windowTitleNotifications = false
    static var systemSettingsPid: pid_t?
    private(set) static var nativeSuppressedWindowTokens: Set<WindowToken> = []
    private static var inFlightCreations: [pid_t: InFlightCreation] = [:]
    static var contextCreator: @MainActor (NSRunningApplication, pid_t, UInt64) async throws -> AppAXContext? = {
        try await AppAXContext.createContext($0, pid: $1, generation: $2)
    }

    @inline(__always)
    static func hasOutstandingFrameWrite(for token: WindowToken) -> Bool {
        contexts[token.pid]?.frameDelivery.hasOutstandingFrameWrite(for: token.windowId) == true
    }

    static func aggregateRuntimeMailboxDepths() -> AppAXMailboxDepths {
        contexts.values.reduce(into: AppAXMailboxDepths()) { depths, context in
            depths.add(context.frameDelivery.runtimeMailboxDepths)
        }
    }

    @MainActor
    static func getOrCreate(_ nsApp: NSRunningApplication, pid: pid_t) async throws -> AppAXContext? {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        if let existing = contexts[pid] {
            if existing.nsApp === nsApp || !existing.nsApp.isTerminated {
                return existing
            }
            existing.destroy()
        }

        try Task.checkCancellation()

        let inFlight = existingOrStartedInFlightCreation(for: nsApp, pid: pid)
        return try await awaitInFlightCreation(inFlight, pid: pid)
    }

    @MainActor
    private static func existingOrStartedInFlightCreation(
        for nsApp: NSRunningApplication,
        pid: pid_t
    ) -> InFlightCreation {
        if let existingInFlight = inFlightCreations[pid],
           existingInFlight.nsApp === nsApp || !existingInFlight.nsApp.isTerminated
        {
            return existingInFlight
        }
        if let staleInFlight = inFlightCreations.removeValue(forKey: pid) {
            staleInFlight.task?.cancel()
            staleInFlight.finish(with: .success(nil))
        }
        let generation = appAXCallbackGenerationRegistry.currentGeneration
        let created = InFlightCreation(generation: generation, nsApp: nsApp)
        inFlightCreations[pid] = created
        created.task = Task<Void, Never> { @MainActor in
            let result = await runInFlightCreation(created, nsApp: nsApp, pid: pid, generation: generation)
            if inFlightCreations[pid] === created {
                inFlightCreations.removeValue(forKey: pid)
            }
            created.finish(with: result)
        }
        return created
    }

    @MainActor
    private static func runInFlightCreation(
        _ created: InFlightCreation,
        nsApp: NSRunningApplication,
        pid: pid_t,
        generation: UInt64
    ) async -> Result<AppAXContext?, Error> {
        do {
            let context = try await contextCreator(nsApp, pid, generation)
            guard inFlightCreations[pid] === created,
                  appAXCallbackGenerationRegistry.isCurrent(generation)
            else {
                context?.destroy()
                return .success(nil)
            }
            guard let context else { return .success(nil) }
            if nsApp.isTerminated {
                context.destroy()
                return .success(nil)
            }
            registerCreatedContext(context, nsApp: nsApp, pid: pid)
            return .success(context)
        } catch {
            return .failure(error)
        }
    }

    @MainActor
    private static func registerCreatedContext(
        _ context: AppAXContext,
        nsApp: NSRunningApplication,
        pid: pid_t
    ) {
        context.setMacOSAppHidden(macOSHiddenPIDs.contains(pid), for: [])
        for token in nativeSuppressedWindowTokens where token.pid == pid {
            context.setWindowNativeSuppressed(true, for: token.windowId)
        }
        let isSystemSettings = nsApp.bundleIdentifier == DisplaySettingsPage.bundleId
        if isSystemSettings { systemSettingsPid = pid }
        if windowTitleNotifications || isSystemSettings {
            context.setWindowTitleNotifications(true)
        }
        contexts[pid] = context
    }

    @MainActor
    private static func awaitInFlightCreation(
        _ inFlight: InFlightCreation,
        pid: pid_t
    ) async throws -> AppAXContext? {
        let waiterId = inFlight.reserveWaiterId()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    cancelInFlightIfUnawaited(inFlight, pid: pid)
                    return
                }
                inFlight.attachWaiter(waiterId, continuation: continuation)
            }
        } onCancel: {
            Task { @MainActor in
                if inFlight.cancelWaiter(waiterId) {
                    cancelInFlightIfUnawaited(inFlight, pid: pid)
                }
            }
        }
    }

    @MainActor
    private static func cancelInFlightIfUnawaited(_ inFlight: InFlightCreation, pid: pid_t) {
        guard !inFlight.hasWaiters, inFlight.finishedResult == nil else { return }
        if inFlightCreations[pid] === inFlight {
            inFlightCreations.removeValue(forKey: pid)
        }
        inFlight.task?.cancel()
        inFlight.finish(with: .failure(CancellationError()))
    }

    @MainActor
    @discardableResult
    static func handleApplicationTerminated(_ app: NSRunningApplication, pid: pid_t) -> Bool {
        if let existing = contexts[pid], existing.nsApp !== app, !existing.nsApp.isTerminated {
            return false
        }
        if let inFlight = inFlightCreations[pid] {
            guard inFlight.nsApp === app || inFlight.nsApp.isTerminated else {
                return false
            }
            inFlightCreations.removeValue(forKey: pid)
            inFlight.task?.cancel()
            inFlight.finish(with: .success(nil))
        }
        setMacOSAppHidden(false, pid: pid, windowIds: [])
        clearNativeSuppressedWindows(for: pid)
        if let context = contexts[pid], context.nsApp === app || context.nsApp.isTerminated {
            context.destroy()
        }
        return true
    }

    @MainActor
    static func shutdownAll(completion: (@MainActor @Sendable () -> Void)? = nil) {
        appAXCallbackGenerationRegistry.advance()
        let pending = Array(inFlightCreations.values)
        inFlightCreations.removeAll()
        for inFlight in pending {
            inFlight.task?.cancel()
            inFlight.finish(with: .success(nil))
        }
        for context in Array(contexts.values) { context.destroy() }
        systemSettingsPid = nil
        macOSHiddenPIDs.removeAll()
        nativeSuppressedWindowTokens.removeAll()
        if let completion { workerLifetime.whenFinished(completion) }
    }

    @MainActor
    static func setMacOSAppHidden(_ hidden: Bool, pid: pid_t, windowIds: [Int]) {
        if hidden {
            macOSHiddenPIDs.insert(pid)
        } else {
            macOSHiddenPIDs.remove(pid)
        }
        contexts[pid]?.setMacOSAppHidden(hidden, for: windowIds)
    }

    @MainActor
    static func setWindowTitleNotifications(_ enabled: Bool) {
        guard enabled != windowTitleNotifications else { return }
        windowTitleNotifications = enabled
        for context in contexts.values where context.pid != systemSettingsPid {
            context.setWindowTitleNotifications(enabled)
        }
    }

    @MainActor
    static func isMacOSAppHidden(pid: pid_t) -> Bool {
        macOSHiddenPIDs.contains(pid)
    }

    @discardableResult
    static func setWindowNativeSuppressed(_ suppressed: Bool, token: WindowToken) -> Bool {
        let changed = suppressed
            ? nativeSuppressedWindowTokens.insert(token).inserted
            : nativeSuppressedWindowTokens.remove(token) != nil
        guard changed else { return false }
        contexts[token.pid]?.setWindowNativeSuppressed(suppressed, for: token.windowId)
        return true
    }

    static func rekeyNativeSuppressedWindow(from oldToken: WindowToken, to newToken: WindowToken) {
        let wasSuppressed = nativeSuppressedWindowTokens.remove(oldToken) != nil
        if wasSuppressed {
            nativeSuppressedWindowTokens.insert(newToken)
        }
        if oldToken != newToken {
            contexts[oldToken.pid]?.setWindowNativeSuppressed(false, for: oldToken.windowId)
        }
        contexts[newToken.pid]?.setWindowNativeSuppressed(
            nativeSuppressedWindowTokens.contains(newToken),
            for: newToken.windowId
        )
    }

    static func clearNativeSuppressedWindows(for pid: pid_t) {
        for token in nativeSuppressedWindowTokens.filter({ $0.pid == pid }) {
            setWindowNativeSuppressed(false, token: token)
        }
    }

    static func remove(_ context: AppAXContext) {
        guard contexts[context.pid] === context else { return }
        contexts.removeValue(forKey: context.pid)
        if systemSettingsPid == context.pid { systemSettingsPid = nil }
    }
}
