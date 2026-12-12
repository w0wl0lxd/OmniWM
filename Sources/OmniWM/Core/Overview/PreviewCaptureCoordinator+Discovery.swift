// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
import ScreenCaptureKit

extension PreviewCaptureCoordinator {
    @MainActor
    final class DiscoveryRace {
        var continuation: CheckedContinuation<Void, Never>?
        var outcome: Result<[SCWindow], any Error>?
        var timeoutTask: Task<Void, Never>?
        var discoverTask: Task<Void, Never>?

        func finish(_ outcome: Result<[SCWindow], any Error>?) {
            guard let continuation else { return }
            self.outcome = outcome
            self.continuation = nil
            timeoutTask?.cancel()
            timeoutTask = nil
            discoverTask?.cancel()
            discoverTask = nil
            continuation.resume()
        }
    }

    @MainActor
    final class DiscoverySession {
        var task: Task<Int?, Never>?
        private var activeWaiters = 0
        private var finished = false
        private var result: Int?
        private var waiters: [UUID: CheckedContinuation<Int?, Never>] = [:]

        func join() async -> Int? {
            if finished { return result }
            if Task.isCancelled { return nil }
            let id = UUID()
            activeWaiters += 1
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if finished {
                        activeWaiters -= 1
                        continuation.resume(returning: result)
                    } else if Task.isCancelled {
                        activeWaiters -= 1
                        cancelIfAbandoned()
                        continuation.resume(returning: nil)
                    } else {
                        waiters[id] = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancelWaiter(id)
                }
            }
        }

        func complete(with count: Int?) {
            guard !finished else { return }
            finished = true
            result = count
            task = nil
            let pending = waiters
            waiters.removeAll()
            activeWaiters = 0
            for continuation in pending.values {
                continuation.resume(returning: count)
            }
        }

        private func cancelWaiter(_ id: UUID) {
            guard let continuation = waiters.removeValue(forKey: id) else { return }
            activeWaiters -= 1
            cancelIfAbandoned()
            continuation.resume(returning: nil)
        }

        private func cancelIfAbandoned() {
            guard activeWaiters == 0, !finished else { return }
            finished = true
            task?.cancel()
            task = nil
        }
    }

    func window(for token: WindowToken) async -> (window: SCWindow?, discoveredCount: Int?) {
        if let window = windowsByToken[token] { return (window, nil) }
        if Task.isCancelled { return (nil, nil) }
        if let discoverySession {
            _ = await discoverySession.join()
            return (windowsByToken[token], nil)
        }
        let session = DiscoverySession()
        discoverySession = session
        session.task = Task { @MainActor [weak self, weak session] () -> Int? in
            defer {
                if let self, self.discoverySession === session {
                    self.discoverySession = nil
                }
            }
            guard let self else {
                session?.complete(with: nil)
                return nil
            }
            let count: Int?
            do {
                guard let windows = try await discoverWindowsWithinTimeout() else {
                    if !Task.isCancelled {
                        FallbackFiringRecorder.shared.note(.capture, "overviewContentTimeout")
                    }
                    session?.complete(with: nil)
                    return nil
                }
                windowsByToken = Self.indexDiscoveredWindows(
                    windows,
                    isCaptureEligible: { ownedWindowRegistry.isCaptureEligible(windowNumber: $0) }
                )
                count = windowsByToken.count
            } catch is CancellationError {
                session?.complete(with: nil)
                return nil
            } catch {
                ScreenCapturePermissionMonitor.shared.noteCaptureFailure(error)
                FallbackFiringRecorder.shared.note(.capture, "overviewContentException")
                session?.complete(with: nil)
                return nil
            }
            session?.complete(with: count)
            return count
        }
        let discoveredCount = await session.join()
        if discoverySession === session, session.task == nil {
            discoverySession = nil
        }
        return (windowsByToken[token], discoveredCount)
    }

    static func indexDiscoveredWindows<Window>(
        _ windows: [Window],
        token: (Window) -> WindowToken?,
        isCaptureEligible: (Int) -> Bool
    ) -> [WindowToken: Window] {
        Dictionary(
            windows.compactMap { window in
                guard let key = token(window), isCaptureEligible(key.windowId) else { return nil }
                return (key, window)
            },
            uniquingKeysWith: { _, latest in latest }
        )
    }

    private static func indexDiscoveredWindows(
        _ windows: [SCWindow],
        isCaptureEligible: (Int) -> Bool
    ) -> [WindowToken: SCWindow] {
        indexDiscoveredWindows(
            windows,
            token: { window in
                guard let app = window.owningApplication else { return nil }
                return WindowToken(pid: app.processID, windowId: Int(window.windowID))
            },
            isCaptureEligible: isCaptureEligible
        )
    }

    private func discoverWindowsWithinTimeout() async throws -> [SCWindow]? {
        let race = DiscoveryRace()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                    return
                }
                race.continuation = continuation
                let timeout = Task { @MainActor [sleep] in
                    do {
                        try await sleep(Self.discoveryTimeout)
                    } catch {
                        return
                    }
                    race.finish(nil)
                }
                let discover = Task { @MainActor [discoverWindows] in
                    do {
                        let windows = try await discoverWindows()
                        race.finish(.success(windows))
                    } catch {
                        race.finish(.failure(error))
                    }
                }
                race.timeoutTask = timeout
                race.discoverTask = discover
            }
        } onCancel: {
            Task { @MainActor in
                race.finish(.failure(CancellationError()))
            }
        }
        try Task.checkCancellation()
        return try race.outcome?.get()
    }
}
